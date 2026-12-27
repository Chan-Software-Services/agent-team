use std::path::PathBuf;

reasons! {
    VcsReason {
        NotAPrUrl(String) as (url) => "not_a_pr_url", Refused, |formatter| {
            write!(
                formatter,
                "'{url}' is not a PR's URL, which looks like https://github.com/<owner>/<name>/pull/<number>"
            )
        };
        NoPr(String) as (url) => "no_pr", Refused, |formatter| {
            write!(formatter, "no PR {url} on GitHub")
        };
        CommandFailed { command: String, cause: String }
            as { command, cause }
            => "command_failed", Unavailable, |formatter| {
            write!(formatter, "{command} failed: {cause}")
        };
        UnreadableAnswer { command: String, cause: String }
            as { command, cause }
            => "unreadable_answer", Unavailable, |formatter| {
            write!(formatter, "{command} answered what cannot be read: {cause}")
        };
        InvalidWorkerLogin(PathBuf) as (path) => "invalid_worker_login", Refused, |formatter| {
            write!(
                formatter,
                "{} is not one login=<a GitHub login> line",
                path.display()
            )
        };
        ReviewerAppMalformed(PathBuf) as (path) => "reviewer_app_malformed", Refused, |formatter| {
            write!(
                formatter,
                "{} is not one id=<n> line and one slug=<s> line",
                path.display()
            )
        };
        ReviewerAppReposMalformed(PathBuf) as (path) => "reviewer_app_repos_malformed", Refused, |formatter| {
            write!(
                formatter,
                "{} is not one <owner>/<name> line per repository",
                path.display()
            )
        };
        GitFailed { command: String, cause: String }
            as { command, cause }
            => "git_failed", Refused, |formatter| {
            write!(formatter, "{command} failed: {cause}")
        };
    }
}
