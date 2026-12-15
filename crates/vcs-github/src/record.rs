use std::fs::{self, DirBuilder};
use std::io;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use team_model::error::{Error, FileAction, PlatformReason, VcsReason};
use team_platform::{Platform, ProcessSpec, Stdio, files};
use team_vcs::lineage::{self, GitOutput};
use team_vcs::types::{Record, RecordRead, RecordWrite};

use crate::git::{BoundedGit, within};

static SCRATCH: AtomicU64 = AtomicU64::new(0);
const NO_SUCH_REMOTE: i32 = 2;

pub fn read(
    git: &BoundedGit,
    limit: Duration,
    repo: &Path,
    remote: &str,
    ref_name: &str,
    file: &str,
) -> Result<RecordRead, Error> {
    let call = Call { git, limit, repo };
    let branch = format!("refs/heads/{ref_name}");
    let tracking = format!("refs/remotes/{remote}/{ref_name}");
    let listed = match call.net("git ls-remote", &["ls-remote", remote, &branch])? {
        Ok(listed) => listed,
        Err(failure) => {
            let named = call.run(&["remote", "get-url", remote], Stdio::Null, Stdio::Null)?;
            if named.is_some_and(|output| output.code == Some(NO_SUCH_REMOTE)) {
                return Ok(RecordRead::NoRemote);
            }
            return Ok(failure.read());
        }
    };
    let Some(listed_tip) = listed.stdout.lines().find_map(|line| {
        let (tip, name) = line.split_once('\t')?;
        (name == branch).then(|| tip.to_owned())
    }) else {
        let _moved_by_the_next_read = call.local(&["update-ref", "-d", &tracking]);
        return Ok(RecordRead::Absent);
    };
    if !call.succeeds(&["cat-file", "-e", &format!("{listed_tip}^{{commit}}")])? {
        let fetch = [
            "fetch",
            "-q",
            "--no-tags",
            "--no-write-fetch-head",
            remote,
            &listed_tip,
        ];
        if let Err(failure) = call.net("git fetch", &fetch)? {
            return Ok(failure.read());
        }
    }
    let _moved_by_the_next_read = call.local(&["update-ref", &tracking, &listed_tip]);
    let tip = listed_tip;
    let bytes = call.blob(&tip, file)?;
    Ok(RecordRead::Found { tip, bytes })
}

pub fn write(
    git: &BoundedGit,
    limit: Duration,
    repo: &Path,
    remote: &str,
    ref_name: &str,
    record: Record<'_>,
) -> Result<RecordWrite, Error> {
    let call = Call { git, limit, repo };
    let scratch = Scratch::new(git.platform.as_ref())?;
    let bytes = scratch.write("record", record.bytes)?;
    let blob = call.made(&["hash-object", "-w", "--stdin"], bytes)?;
    let entry = scratch.write(
        "tree",
        format!("100644 blob {blob}\t{}\n", record.file).as_bytes(),
    )?;
    let tree = call.made(&["mktree"], entry)?;
    let mut commit_tree = vec!["commit-tree", tree.as_str()];
    if let Some(parent) = record.parent {
        commit_tree.extend(["-p", parent]);
    }
    commit_tree.extend(["-m", record.message]);
    let commit = call.local(&commit_tree)?.stdout.trim().to_owned();
    let branch = format!("refs/heads/{ref_name}");
    let push = ["push", "--porcelain", remote, &format!("{commit}:{branch}")];
    let pushed = call.run(&push, Stdio::Null, Stdio::Capture)?;
    if let Some(GitOutput { code: Some(0), .. }) = pushed {
        let _moved_by_the_next_read = call.local(&[
            "update-ref",
            &format!("refs/remotes/{remote}/{ref_name}"),
            &commit,
        ]);
        return Ok(RecordWrite::Written(commit));
    }
    let refused = pushed.as_ref().and_then(|output| {
        output
            .stdout
            .lines()
            .find(|line| line.starts_with('!'))
            .map(|line| line.split('\t').nth(2).unwrap_or(line))
    });
    Ok(match refused {
        Some(reason) => RecordWrite::Rejected(without_credentials(reason)),
        None => net_refusal("git push", pushed.as_ref(), limit).write(),
    })
}

pub fn file_at(
    git: &BoundedGit,
    limit: Duration,
    repo: &Path,
    commit: &str,
    path: &str,
) -> Result<Vec<u8>, Error> {
    Call { git, limit, repo }.blob(commit, path)
}

struct Call<'a> {
    git: &'a BoundedGit,
    limit: Duration,
    repo: &'a Path,
}

impl Call<'_> {
    fn run(
        &self,
        arguments: &[&str],
        stdin: Stdio,
        stdout: Stdio,
    ) -> Result<Option<GitOutput>, Error> {
        let mut spec = ProcessSpec::new(&self.git.git)
            .args(["-C"])
            .args([self.repo])
            .args(arguments);
        self.git.identity.apply(&mut spec);
        spec.environment
            .push(("GIT_TERMINAL_PROMPT".into(), "0".into()));
        spec.stdin = stdin;
        spec.stdout = stdout;
        spec.stderr = Stdio::Capture;
        within(self.git.platform.as_ref(), &spec, self.limit)
    }

    fn net(&self, what: &str, arguments: &[&str]) -> Result<Result<GitOutput, NetFailure>, Error> {
        let output = self.run(arguments, Stdio::Null, Stdio::Capture)?;
        Ok(match output {
            Some(output) if output.code == Some(0) => Ok(output),
            output => Err(net_refusal(what, output.as_ref(), self.limit)),
        })
    }

    fn command_text(&self, arguments: &[&str]) -> String {
        without_credentials(&lineage::command_text(self.repo, arguments))
    }

    fn ended(&self, arguments: &[&str], output: Option<GitOutput>) -> Result<GitOutput, Error> {
        output.ok_or_else(|| {
            Error::from(PlatformReason::CommandTimedOut {
                command: self.command_text(arguments),
                limit: self.limit,
            })
        })
    }

    fn checked(&self, arguments: &[&str], output: Option<GitOutput>) -> Result<GitOutput, Error> {
        let output = self.ended(arguments, output)?;
        if output.code == Some(0) {
            return Ok(output);
        }
        Err(Error::from(VcsReason::GitFailed {
            command: self.command_text(arguments),
            cause: without_credentials(&lineage::cause_of(&output)),
        }))
    }

    fn local(&self, arguments: &[&str]) -> Result<GitOutput, Error> {
        let output = self.run(arguments, Stdio::Null, Stdio::Capture)?;
        self.checked(arguments, output)
    }

    fn succeeds(&self, arguments: &[&str]) -> Result<bool, Error> {
        let output = self.run(arguments, Stdio::Null, Stdio::Null)?;
        Ok(self.ended(arguments, output)?.code == Some(0))
    }

    fn made(&self, arguments: &[&str], input: PathBuf) -> Result<String, Error> {
        let output = self.run(arguments, Stdio::File(input), Stdio::Capture)?;
        Ok(self.checked(arguments, output)?.stdout.trim().to_owned())
    }

    fn blob(&self, commit: &str, path: &str) -> Result<Vec<u8>, Error> {
        let platform = self.git.platform.as_ref();
        let scratch = Scratch::new(platform)?;
        let out = scratch.path("blob");
        let arguments = ["cat-file", "blob", &format!("{commit}:{path}")];
        let output = self.run(&arguments, Stdio::Null, Stdio::File(out.clone()))?;
        self.checked(&arguments, output)?;
        Ok(platform.read(&out)?.unwrap_or_default())
    }
}

const LOGIN_REFUSED_BY_AS_IN_GITHUB_LOGIN_SH: [&str; 12] = [
    "error: records login: ",
    "authentication failed",
    "could not read username",
    "could not read password",
    "told us to quit",
    "invalid username or password",
    "permission denied (publickey",
    "returned error: 401",
    "returned error: 403",
    "repository not found",
    "access denied",
    "403 forbidden",
];

fn login_refused(stderr: &str) -> bool {
    let stderr = stderr.to_lowercase();
    LOGIN_REFUSED_BY_AS_IN_GITHUB_LOGIN_SH
        .iter()
        .any(|said| stderr.contains(said))
}

struct NetFailure {
    reason: String,
    login_refused: bool,
}

impl NetFailure {
    fn read(self) -> RecordRead {
        if self.login_refused {
            RecordRead::LoginRefused(self.reason)
        } else {
            RecordRead::Unreachable(self.reason)
        }
    }

    fn write(self) -> RecordWrite {
        if self.login_refused {
            RecordWrite::LoginRefused(self.reason)
        } else {
            RecordWrite::Unreachable(self.reason)
        }
    }
}

fn net_refusal(what: &str, output: Option<&GitOutput>, limit: Duration) -> NetFailure {
    NetFailure {
        reason: net_failure(what, output, limit),
        login_refused: output.is_some_and(|output| login_refused(&output.stderr)),
    }
}

#[must_use]
pub fn net_failure(what: &str, output: Option<&GitOutput>, limit: Duration) -> String {
    let said = output.and_then(|output| {
        output.stderr.lines().find_map(|line| {
            line.strip_prefix("fatal: ")
                .or_else(|| line.strip_prefix("error: "))
        })
    });
    let why = match (said.filter(|said| !said.is_empty()), output) {
        (Some(said), _) => without_credentials(said),
        (None, None) => format!("no answer in {}", seconds_or_milliseconds(limit)),
        (None, Some(output)) => match output.code {
            Some(code) => format!("exit {code}"),
            None => "killed by a signal".to_owned(),
        },
    };
    format!("{what}: {why}")
}

fn seconds_or_milliseconds(limit: Duration) -> String {
    if limit.subsec_nanos() == 0 {
        format!("{}s", limit.as_secs())
    } else {
        format!("{}ms", limit.as_millis())
    }
}

#[must_use]
pub fn without_credentials(text: &str) -> String {
    let mut kept = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find("//") {
        let (before, after) = rest.split_at(at + 2);
        let end = after
            .find(|letter: char| letter == '/' || letter == '@' || letter.is_whitespace())
            .unwrap_or(after.len());
        match after.get(end..).and_then(|tail| tail.strip_prefix('@')) {
            Some(tail) => {
                kept.push_str(before);
                rest = tail;
            }
            None => {
                let (first, next) = rest.split_at(at + 1);
                kept.push_str(first);
                rest = next;
            }
        }
    }
    kept.push_str(rest);
    kept
}

struct Scratch<'a> {
    platform: &'a dyn Platform,
    dir: PathBuf,
}

impl<'a> Scratch<'a> {
    fn new(platform: &'a dyn Platform) -> Result<Self, Error> {
        let root = platform.temp_dir();
        let mut builder = DirBuilder::new();
        builder.mode(0o700);
        loop {
            let number = SCRATCH.fetch_add(1, Ordering::Relaxed);
            let dir = root.join(format!("team-vcs-record-{}-{number}", process::id()));
            match builder.create(&dir) {
                Ok(()) => return Ok(Self { platform, dir }),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    fs::create_dir_all(&root).map_err(|error| {
                        files::unavailable(FileAction::CreateDirectory, &root, &error)
                    })?;
                }
                Err(error) => {
                    return Err(files::unavailable(
                        FileAction::CreateDirectory,
                        &dir,
                        &error,
                    ));
                }
            }
        }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }

    fn write(&self, name: &str, bytes: &[u8]) -> Result<PathBuf, Error> {
        let path = self.path(name);
        self.platform.replace_atomically(&path, bytes)?;
        Ok(path)
    }
}

impl Drop for Scratch<'_> {
    fn drop(&mut self) {
        let _removed = fs::remove_dir_all(&self.dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn failed(stderr: &str, code: Option<i32>) -> GitOutput {
        GitOutput {
            code,
            stdout: String::new(),
            stderr: stderr.to_owned(),
        }
    }

    #[test]
    fn credentials_are_cut_from_each_url() {
        for (text, kept) in [
            (
                "unable to access 'https://user:s3cret@host.invalid/o/r.git/': 403",
                "unable to access 'https://host.invalid/o/r.git/': 403",
            ),
            (
                "a https://token@host/x and ssh://git@host:22/y",
                "a https://host/x and ssh://host:22/y",
            ),
            ("///user@host", "///host"),
            ("no url here", "no url here"),
            (
                "https://host/path@not-credentials",
                "https://host/path@not-credentials",
            ),
            ("ends with //", "ends with //"),
        ] {
            assert_eq!(without_credentials(text), kept, "{text}");
        }
    }

    #[test]
    fn a_login_is_refused_on_the_helpers_line_or_the_patterns_of_the_bash_twin() {
        for (stderr, refused) in [
            (
                "error: records login: ~/t holds no fine-grained token\n",
                true,
            ),
            (
                "fatal: Authentication failed for 'https://h/o/r.git/'\n",
                true,
            ),
            (
                "fatal: could not read Username for 'https://h': terminal prompts disabled\n",
                true,
            ),
            ("remote: Invalid username or password.\n", true),
            (
                "fatal: unable to access 'https://h/': The requested URL returned error: 403\n",
                true,
            ),
            ("remote: Repository not found.\n", true),
            ("git@h: Permission denied (publickey).\n", true),
            (
                "fatal: unable to access 'https://h/': Could not resolve host: h\n",
                false,
            ),
            (
                "fatal: unable to access 'https://h/': The requested URL returned error: 502\n",
                false,
            ),
            ("", false),
        ] {
            assert_eq!(login_refused(stderr), refused, "{stderr}");
        }
    }

    fn spelled(pattern: &str) -> Vec<String> {
        let mut depth = 0;
        let mut escaped = false;
        let mut branches = Vec::new();
        let mut word = String::new();
        for c in pattern.chars() {
            if escaped {
                escaped = false;
            } else if c == '\\' {
                escaped = true;
            } else if c == '(' {
                depth += 1;
            } else if c == ')' {
                depth -= 1;
            } else if c == '|' && depth == 0 {
                branches.push(std::mem::take(&mut word));
                continue;
            }
            word.push(c);
        }
        branches.push(word);
        branches
            .iter()
            .flat_map(|branch| spelled_branch(branch))
            .collect()
    }

    fn spelled_branch(branch: &str) -> Vec<String> {
        let mut forms = vec![String::new()];
        let mut chars = branch.chars().peekable();
        while let Some(c) = chars.next() {
            let options: Vec<String> = match c {
                '\\' => vec![
                    chars
                        .next()
                        .expect("a character after the backslash")
                        .to_string(),
                ],
                '(' => {
                    let mut depth = 1;
                    let mut inner = String::new();
                    for c in chars.by_ref() {
                        match c {
                            '(' => depth += 1,
                            ')' => depth -= 1,
                            _ => {}
                        }
                        if depth == 0 {
                            break;
                        }
                        inner.push(c);
                    }
                    spelled(&inner)
                }
                '[' => chars
                    .by_ref()
                    .take_while(|c| *c != ']')
                    .map(|c| c.to_string())
                    .collect(),
                other => vec![other.to_string()],
            };
            forms = forms
                .iter()
                .flat_map(|head| options.iter().map(move |option| format!("{head}{option}")))
                .collect();
        }
        forms
    }

    #[test]
    fn the_patterns_here_are_the_ones_login_refused_by_in_github_login_sh_matches() {
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib/github-login.sh");
        let text = fs::read_to_string(&script).expect("bin/lib/github-login.sh is in the checkout");
        let body = text
            .split("login_refused_by() {")
            .nth(1)
            .and_then(|rest| rest.split("grep -qiE '").nth(1))
            .and_then(|rest| rest.split("' \"$1\"").next())
            .expect("login_refused_by greps one quoted pattern");
        let mut bash: Vec<String> = spelled(body)
            .into_iter()
            .map(|said| said.to_lowercase())
            .collect();
        bash.sort();
        let mut here: Vec<String> = LOGIN_REFUSED_BY_AS_IN_GITHUB_LOGIN_SH
            .iter()
            .filter(|said| **said != "error: records login: ")
            .map(|said| (*said).to_owned())
            .collect();
        here.sort();
        let missing_here: Vec<_> = bash.iter().filter(|said| !here.contains(said)).collect();
        let missing_there: Vec<_> = here.iter().filter(|said| !bash.contains(said)).collect();
        assert!(
            missing_here.is_empty() && missing_there.is_empty(),
            "login_refused_by matches {missing_here:?} that LOGIN_REFUSED_BY_AS_IN_GITHUB_LOGIN_SH lacks, and the list holds {missing_there:?} that login_refused_by does not match"
        );
    }

    #[test]
    fn a_failure_with_no_output_or_none_known_stays_unreachable() {
        let limit = Duration::from_secs(60);
        for output in [
            None,
            Some(failed("fatal: the remote end hung up\n", Some(128))),
        ] {
            let failure = net_refusal("git push", output.as_ref(), limit);
            assert!(matches!(failure.read(), RecordRead::Unreachable(_)));
        }
        let refused = failed("error: records login: none\n", Some(128));
        assert!(matches!(
            net_refusal("git push", Some(&refused), limit).write(),
            RecordWrite::LoginRefused(_)
        ));
    }

    #[test]
    fn a_net_failure_says_gits_first_fatal_or_error_line() {
        let limit = Duration::from_secs(60);
        for (output, why) in [
            (
                Some(failed(
                    "warning: noise\nerror: could not read Username for 'https://a:b@h': no\nfatal: later\n",
                    Some(128),
                )),
                "git push: could not read Username for 'https://h': no",
            ),
            (
                Some(failed("hint: none\n", Some(128))),
                "git push: exit 128",
            ),
            (Some(failed("fatal: \n", Some(1))), "git push: exit 1"),
            (Some(failed("", None)), "git push: killed by a signal"),
            (None, "git push: no answer in 60s"),
        ] {
            assert_eq!(net_failure("git push", output.as_ref(), limit), why);
        }
        assert_eq!(
            net_failure("git fetch", None, Duration::from_millis(200)),
            "git fetch: no answer in 200ms"
        );
    }
}
