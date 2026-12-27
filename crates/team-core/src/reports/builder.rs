use std::path::Path;
use std::time::Duration;

use serde::Deserialize;
use serde_json::Value;
use team_model::canonical::{RepoMoves, as_read};
use team_model::error::{Class, Error, PlatformReason};
use team_model::event::{BranchRenamed, Launch, Merged, Opened, WorktreeAdded};
use team_model::ids::TaskId;
use team_model::models::RESUMES;
use team_model::plan::whole_by_its_pr;
use team_model::registry::Registry;
use team_model::report::{MergedBase, Pr, ReviewReady, TicketDone};
use team_model::role::Role;
use team_platform::{Finished, ProcessSpec, Stdio};

use super::simple::{Check, Events, text_value};
use super::{Context, Fields, PULL_HOST, Sender, Unlogged, is_sha, pr_url};
use crate::ledger::ledger_path;

const CHILD_LIMIT: Duration = Duration::from_secs(60);

const WHOLE_TASK_TEMPLATE: &str = "builder-fix";

const WHOLE_TASK_TICKET_DONE: &str = "you were launched on the whole task, so nobody else builds its \
    other tickets and no ticket-done is taken from you: go on with the next ticket, and once all are \
    built, deliver and report as your brief's delivery section says";

#[derive(Deserialize)]
struct Ticket {
    ticket: String,
    project: String,
    file: String,
    phase: u64,
    state: State,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
enum State {
    Running,
    Built,
    Done,
    Blocked,
    Waiting,
    Ready,
}

impl State {
    fn is_for_a_pr_to_carry(self) -> bool {
        match self {
            Self::Blocked | Self::Waiting | Self::Ready => true,
            Self::Running | Self::Built | Self::Done => false,
        }
    }
}

enum ChildFailure {
    ExitedSaying(String),
    Failed(Error),
}

impl ChildFailure {
    fn unlogged(self, refusal: impl FnOnce(&str) -> String) -> Unlogged {
        match self {
            Self::ExitedSaying(why) => Unlogged::Refused(vec![refusal(&why)]),
            Self::Failed(error) => unlogged(error, |error| refusal(&error.to_string())),
        }
    }
}

pub fn ticket_done(
    context: &Context<'_>,
    task: &TaskId,
    sender: &Sender,
    done: &TicketDone,
) -> Result<Vec<(&'static str, Fields)>, Unlogged> {
    if on_the_whole_task(context, task, &sender.session)? {
        return Err(vec![WHOLE_TASK_TICKET_DONE.to_owned()].into());
    }
    let mut check = Check::new("ticket-done");
    let ticket = check.filled("ticket", &done.ticket);
    if !ticket.is_empty() && !(ticket.len() == 2 && ticket.bytes().all(|b| b.is_ascii_digit())) {
        check.refuse(format!(
            "the ticket-done report's ticket is the ticket's two digits; got '{ticket}'"
        ));
    }
    let commits: Vec<&str> = done.commits.iter().map(|commit| commit.trim()).collect();
    if commits.is_empty() {
        check.refuse(
            "the ticket-done report's commits are empty; give one or more shas of 7 to 40 hex digits"
                .to_owned(),
        );
    }
    for commit in commits.iter().filter(|commit| !is_sha(commit)) {
        check.refuse(format!(
            "the ticket-done report's commit '{commit}' is not a sha of 7 to 40 hex digits"
        ));
    }
    let line = done
        .line
        .as_deref()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(|line| check.line("line", line));
    check.done()?;
    let mut fields = fields([
        ("ticket", text_value(ticket)),
        ("commits", Value::from(commits)),
    ]);
    fields.extend(line.map(|line| ("note".to_owned(), text_value(line))));
    Ok(vec![("ticket-done", fields), builders_done(sender, None)])
}

pub fn review_ready(sender: &Sender, ready: &ReviewReady) -> Events {
    let mut check = Check::new("review-ready");
    let sha = sha_field(&mut check, "sha", &ready.sha);
    check.done()?;
    Ok(vec![builders_done(
        sender,
        Some(format!("review-ready {sha}")),
    )])
}

pub fn merged_base(sender: &Sender, merged: &MergedBase) -> Events {
    let mut check = Check::new("merged-base");
    let base = check.word("base", &merged.base, "the base branch it merged");
    let sha = sha_field(&mut check, "sha", &merged.sha);
    let conflicts: Vec<&str> = merged
        .conflicts
        .iter()
        .map(|path| check.line("conflict", path))
        .collect();
    check.done()?;
    let conflicts = if conflicts.is_empty() {
        "none".to_owned()
    } else {
        conflicts.join(", ")
    };
    Ok(vec![builders_done(
        sender,
        Some(format!("merged {base} {sha} conflicts: {conflicts}")),
    )])
}

pub fn pr(
    context: &Context<'_>,
    task: &TaskId,
    pr: &Pr,
) -> Result<Vec<(&'static str, Fields)>, Unlogged> {
    let mut check = Check::new("pr");
    let url = check.filled("url", &pr.url);
    let parsed = pr_url(url).and_then(|(repo, number)| Some((repo, number.parse::<u64>().ok()?)));
    if !url.is_empty() && parsed.is_none() {
        check.refuse(format!(
            "the pr report's url is a PR's full url, {PULL_HOST}<owner>/<repo>/pull/<number>; got '{url}'"
        ));
    }
    if let Some(merged) = &pr.merged {
        check.word("merged base", &merged.base, "the base branch it merged");
        for path in &merged.conflicts {
            check.line("merged conflict", path);
        }
    }
    check.done()?;
    let Some((repo, number)) = parsed else {
        return Err(vec![format!("the pr report's url '{url}' is no PR url")].into());
    };
    let moves = RepoMoves::embedded();
    let repo = moves.canonical_repo(repo);
    let events = task_events(context, task, "pr")?;
    let project = project_of(context, task, &events, &repo, url)?;
    let read = context
        .vcs
        .pr(&format!("{PULL_HOST}{repo}/pull/{number}"))
        .map_err(|error| {
            unlogged(error, |error| {
                format!("{error}, so the pr report logged nothing")
            })
        })?;
    if !is_sha(&read.head_sha) {
        return Err(vec![format!(
            "cannot read {url} on GitHub (its head '{}' is not a sha of 7 to 40 hex digits), so the pr report logged nothing",
            read.head_sha
        )]
        .into());
    }
    if read.head_branch.is_empty() {
        return Err(vec![format!(
            "cannot read {url} on GitHub (it gives no head branch), so the pr report logged nothing"
        )]
        .into());
    }
    let renamed = (read.head_branch != task_branch(&events, &project))
        .then(|| renamed(task, &project, &read.head_branch))
        .transpose()?;
    let mut logged: Vec<(&'static str, Fields)> = carried(context, task, &events, &project)?
        .into_iter()
        .map(|ticket| {
            (
                "ticket-done",
                fields([
                    ("ticket", text_value(&ticket)),
                    ("commits", Value::from(vec![read.head_sha.as_str()])),
                    ("pr", text_value(url)),
                ]),
            )
        })
        .collect();
    logged.push((
        "pr",
        fields([
            ("url", text_value(&moves.canonical_url(url))),
            ("head", text_value(&read.head_sha)),
        ]),
    ));
    logged.extend(renamed);
    Ok(logged)
}

fn on_the_whole_task(
    context: &Context<'_>,
    task: &TaskId,
    session: &str,
) -> Result<bool, Unlogged> {
    let events = task_events(context, task, "ticket-done")?;
    let Some(launch) = events
        .iter()
        .rfind(|event| kind(event) == Launch::KIND && text(event, "session") == session)
    else {
        return Ok(false);
    };
    let template = match text(launch, "template") {
        resume if RESUMES.contains(&resume) => {
            resumed_template(context, task, &events, text(launch, "brief"))?
        }
        template => template,
    };
    Ok(template == WHOLE_TASK_TEMPLATE)
}

fn resumed_template<'event>(
    context: &Context<'_>,
    task: &TaskId,
    events: &'event [Value],
    brief: &str,
) -> Result<&'event str, Unlogged> {
    let path = context
        .home
        .join("tasks")
        .join(task.as_str())
        .join(format!("{brief}.json"));
    let bytes = context
        .platform
        .read(&path)
        .map_err(|error| {
            unlogged(error, |error| {
                format!(
                    "cannot read your brief's record, so the ticket-done report logged nothing: {error}"
                )
            })
        })?
        .unwrap_or_default();
    let record = serde_json::from_slice::<Value>(&bytes).unwrap_or_default();
    let resumed = record
        .pointer("/values/brief")
        .and_then(Value::as_str)
        .and_then(|path| Path::new(path).file_stem()?.to_str());
    Ok(events
        .iter()
        .rfind(|event| kind(event) == Launch::KIND && resumed == Some(text(event, "brief")))
        .map_or("", |launch| text(launch, "template")))
}

fn builders_done(sender: &Sender, report: Option<String>) -> (&'static str, Fields) {
    let mut done = fields([
        ("role", text_value(Role::Builder.word())),
        ("session", text_value(&sender.session)),
    ]);
    done.extend(report.map(|report| ("report".to_owned(), Value::from(report))));
    ("done", done)
}

fn fields<'field>(pairs: impl IntoIterator<Item = (&'field str, Value)>) -> Fields {
    pairs
        .into_iter()
        .map(|(key, value)| (key.to_owned(), value))
        .collect()
}

fn sha_field<'text>(check: &mut Check, field: &str, text: &'text str) -> &'text str {
    let sha = check.filled(field, text);
    if !sha.is_empty() && !is_sha(sha) {
        check.refuse(format!(
            "the {} report's {field} is a sha of 7 to 40 hex digits; got '{sha}'",
            check.kind()
        ));
    }
    sha
}

fn unlogged(error: Error, refusal: impl FnOnce(&Error) -> String) -> Unlogged {
    match error.class {
        Class::Refused => Unlogged::Refused(vec![refusal(&error)]),
        Class::Unavailable | Class::Conflict | Class::Bug => Unlogged::Later(error),
    }
}

fn task_events(context: &Context<'_>, task: &TaskId, report: &str) -> Result<Vec<Value>, Unlogged> {
    let path = ledger_path(context.home);
    let bytes = context
        .platform
        .read(&path)
        .map_err(|error| {
            unlogged(error, |error| {
                format!("cannot read the ledger, so the {report} report logged nothing: {error}")
            })
        })?
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(&bytes)
        .lines()
        .filter_map(|line| serde_json::from_str::<Value>(line).ok())
        .map(|event| as_read(&event))
        .filter(|event| event.get("task").and_then(Value::as_str) == Some(task.as_str()))
        .collect())
}

fn project_of(
    context: &Context<'_>,
    task: &TaskId,
    events: &[Value],
    repo: &str,
    url: &str,
) -> Result<String, Unlogged> {
    let mut projects: Vec<&str> = Vec::new();
    for event in events {
        if matches!(kind(event), Opened::KIND | WorktreeAdded::KIND)
            && let Some(project) = event.get("project").and_then(Value::as_str)
            && !projects.contains(&project)
        {
            projects.push(project);
        }
    }
    let moves = RepoMoves::embedded();
    let mut names = Vec::new();
    let registry = if projects.is_empty() {
        None
    } else {
        Some(
            team_platform::config::registry(context.platform, context.home).map_err(|error| {
                unlogged(error, |error| {
                    format!(
                        "cannot read the project registry ({}), so the pr report logged nothing",
                        error.to_string().lines().next().unwrap_or_default()
                    )
                })
            })?,
        )
    };
    for project in projects {
        let Some(theirs) = registry
            .as_ref()
            .and_then(|registry| registry.get(project))
            .map(|found| found.repo.as_str())
        else {
            let known = registry.as_ref().map(Registry::names).unwrap_or_default();
            return Err(Unlogged::Refused(vec![format!(
                "cannot read {project}'s repo (unknown project '{project}'; known: {}), so the pr report logged nothing",
                known.join(", ")
            )]));
        };
        names.push(format!("{project} ({theirs})"));
        if moves.canonical_repo(theirs).to_lowercase() == repo.to_lowercase() {
            return Ok(project.to_owned());
        }
    }
    let task = task.as_str();
    Err(vec![if names.is_empty() {
        format!("{url} is in no repo of {task}'s projects: it has none")
    } else {
        format!(
            "{url} is in no repo of {task}'s projects: {}",
            names.join(", ")
        )
    }]
    .into())
}

fn task_branch<'event>(events: &'event [Value], project: &str) -> &'event str {
    events
        .iter()
        .rfind(|event| {
            matches!(
                kind(event),
                Opened::KIND | WorktreeAdded::KIND | BranchRenamed::KIND
            ) && event.get("project").and_then(Value::as_str) == Some(project)
                && event.get("ticket").is_none_or(Value::is_null)
        })
        .and_then(|event| event.get("branch"))
        .and_then(Value::as_str)
        .unwrap_or("")
}

fn renamed(
    task: &TaskId,
    project: &str,
    branch: &str,
) -> Result<(&'static str, Fields), Vec<String>> {
    if !names_task(branch, task.as_str()) {
        return Err(vec![format!(
            "{branch} does not name {}, as a branch of its worktree must",
            task.as_str()
        )]);
    }
    if !git_takes_branch(branch) {
        return Err(vec![format!(
            "{branch} is not a branch name git takes (git check-ref-format --branch)"
        )]);
    }
    Ok((
        "branch-renamed",
        fields([
            ("project", text_value(project)),
            ("branch", text_value(branch)),
        ]),
    ))
}

fn names_task(branch: &str, task: &str) -> bool {
    branch.match_indices(task).any(|(at, found)| {
        let before = branch
            .get(..at)
            .and_then(|before| before.chars().next_back());
        let after = branch
            .get(at + found.len()..)
            .and_then(|after| after.chars().next());
        before.is_none_or(|letter| !letter.is_alphanumeric())
            && after.is_none_or(|letter| !letter.is_ascii_digit())
    })
}

fn git_takes_branch(branch: &str) -> bool {
    let refused_letter = |letter: char| {
        letter.is_ascii_control()
            || matches!(letter, ' ' | '~' | '^' | ':' | '?' | '*' | '[' | '\\')
    };
    !branch.is_empty()
        && branch != "@"
        && !branch.starts_with('-')
        && !branch.ends_with('/')
        && !branch.ends_with('.')
        && !branch.contains("..")
        && !branch.contains("@{")
        && !branch.contains(refused_letter)
        && branch
            .split('/')
            .all(|part| !part.is_empty() && !part.starts_with('.') && !part.ends_with(".lock"))
}

fn carried(
    context: &Context<'_>,
    task: &TaskId,
    events: &[Value],
    project: &str,
) -> Result<Vec<String>, Unlogged> {
    if whole_by_its_pr(events) {
        return Ok(Vec::new());
    }
    let tickets = tickets_of(context, task)?;
    let mine: Vec<&Ticket> = tickets
        .iter()
        .filter(|ticket| ticket.project == project)
        .collect();
    let phases_left = events
        .iter()
        .rfind(|event| {
            kind(event) == Merged::KIND
                && event.get("phases_left").is_some_and(Value::is_array)
                && event
                    .get("project")
                    .filter(|named| !matches!(named, Value::Null | Value::Bool(false)))
                    .is_none_or(|named| named.as_str() == Some(project))
        })
        .and_then(|merged| merged.get("phases_left"))
        .and_then(Value::as_array)
        .filter(|left| !left.is_empty());
    let phase = mine
        .iter()
        .map(|ticket| ticket.phase)
        .filter(|phase| {
            phases_left.is_none_or(|left| left.iter().any(|named| named.as_u64() == Some(*phase)))
        })
        .min();
    let mut carried = Vec::new();
    for ticket in mine {
        if Some(ticket.phase) == phase
            && ticket.state.is_for_a_pr_to_carry()
            && !has_open_box(context, ticket)?
        {
            carried.push(ticket.ticket.clone());
        }
    }
    Ok(carried)
}

fn tickets_of(context: &Context<'_>, task: &TaskId) -> Result<Vec<Ticket>, Unlogged> {
    let refusal = |why: &str| {
        format!(
            "teamd cannot read {}'s tickets ({why}), so it cannot say which tickets the PR carries; fix them, or report blocked with this",
            task.as_str()
        )
    };
    let listed = child(context, "team-tickets", &[task.as_str(), "--json"])
        .map_err(|failure| failure.unlogged(refusal))?;
    serde_json::from_str(&listed).map_err(|error| vec![refusal(&error.to_string())].into())
}

fn has_open_box(context: &Context<'_>, ticket: &Ticket) -> Result<bool, Unlogged> {
    let refusal = |cause: &str| {
        vec![format!(
            "teamd cannot read ticket {}'s file {} ({cause}), so it cannot say whether its boxes are ticked; fix it, or report blocked with this",
            ticket.ticket, ticket.file
        )]
    };
    let bytes = context
        .platform
        .read(Path::new(&ticket.file))
        .map_err(|error| refusal(&error.to_string()))?
        .ok_or_else(|| refusal("it is missing"))?;
    let mut fenced = false;
    for line in String::from_utf8_lossy(&bytes).lines() {
        let line = line.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
        if line.starts_with("```") || line.starts_with("~~~") {
            fenced = !fenced;
        } else if !fenced && opens_a_box(line) {
            return Ok(true);
        }
    }
    Ok(false)
}

fn opens_a_box(line: &str) -> bool {
    let after_marker = if let Some(rest) = line.strip_prefix(['-', '*', '+']) {
        rest
    } else {
        let after_digits = line.trim_start_matches(|letter: char| letter.is_ascii_digit());
        let digits = line.len() - after_digits.len();
        match after_digits.strip_prefix(['.', ')']) {
            Some(rest) if digits > 0 => rest,
            Some(_) | None => return false,
        }
    };
    let spaced = after_marker.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
    spaced.len() < after_marker.len() && spaced.starts_with("[ ]")
}

fn kind(event: &Value) -> &str {
    text(event, "event")
}

fn text<'event>(event: &'event Value, field: &str) -> &'event str {
    event.get(field).and_then(Value::as_str).unwrap_or("")
}

fn child(context: &Context<'_>, script: &str, args: &[&str]) -> Result<String, ChildFailure> {
    let program = context.code.join("bin").join(script);
    let mut spec = ProcessSpec::new(&program).args(args.iter().copied());
    spec.environment
        .push(("TEAM_HOME".into(), context.home.as_os_str().to_owned()));
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let child = context
        .platform
        .spawn(&spec)
        .map_err(ChildFailure::Failed)?;
    let finished = context
        .platform
        .finish(child, Some(CHILD_LIMIT))
        .map_err(ChildFailure::Failed)?;
    output_of(script, finished)
}

fn output_of(script: &str, finished: Finished) -> Result<String, ChildFailure> {
    match finished.status {
        Some(status) if status.success() => Ok(finished.stdout),
        Some(_) => Err(ChildFailure::ExitedSaying(
            finished
                .stderr
                .lines()
                .find(|line| !line.trim().is_empty())
                .map_or_else(|| format!("{script} failed"), str::to_owned),
        )),
        None => Err(ChildFailure::Failed(Error::from(
            PlatformReason::CommandTimedOut {
                command: script.to_owned(),
                limit: CHILD_LIMIT,
            },
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::{LedgerReason, TeamdReason};

    #[test]
    fn a_child_that_did_not_finish_is_unavailable_as_timed_out_naming_it_and_its_limit() {
        let unfinished = Finished {
            status: None,
            stdout: String::new(),
            stderr: String::new(),
        };
        let Err(ChildFailure::Failed(error)) = output_of("team-tickets", unfinished) else {
            panic!("an unfinished child is a failure of its own");
        };
        assert_eq!(
            error,
            Error::from(PlatformReason::CommandTimedOut {
                command: "team-tickets".to_owned(),
                limit: Duration::from_secs(60),
            })
        );
    }

    #[test]
    fn only_a_refused_error_is_a_refusal_and_any_other_is_answered_as_itself() {
        let words = |error: &Error| format!("{error}, so nothing");
        let reason = || team_model::error::VcsReason::NoPr("a url".to_owned());
        let refused = Error::from(reason());
        assert_eq!(
            unlogged(refused.clone(), words),
            Unlogged::Refused(vec![words(&refused)])
        );
        for error in [
            Error::from(LedgerReason::LedgerLockHeld(None)),
            Error::from(TeamdReason::TeamdNotRunning(std::path::PathBuf::from("/h"))),
            Error::from(LedgerReason::LedgerTorn(9)),
        ] {
            assert_eq!(
                unlogged(error.clone(), words),
                Unlogged::Later(error.clone())
            );
            assert_eq!(
                ChildFailure::Failed(error.clone()).unlogged(|why| why.to_owned()),
                Unlogged::Later(error)
            );
        }
        assert_eq!(
            ChildFailure::Failed(refused.clone()).unlogged(|why| format!("({why})")),
            Unlogged::Refused(vec![format!("({refused})")])
        );
    }
}
