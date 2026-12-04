use std::cmp::Ordering;
use std::time::Duration;

use serde_json::Value;
use team_model::canonical::RepoMoves;
use team_model::error::{Class, Error};
use team_model::ids::TaskId;
use team_model::report::{MergedBase, Pr, ReviewReady, TicketDone};
use team_platform::{ProcessSpec, Stdio};

use super::simple::{Check, Events, text_value};
use super::{Context, Fields, Sender};
use crate::ledger::ledger_path;

const CHILD_LIMIT: Duration = Duration::from_secs(60);
const GITHUB: &str = "https://github.com/";

pub fn ticket_done(sender: &Sender, done: &TicketDone) -> Events {
    let mut check = Check::new("ticket-done");
    builders_only(&mut check, sender);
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
    builders_only(&mut check, sender);
    let sha = sha_field(&mut check, "sha", &ready.sha);
    check.done()?;
    Ok(vec![builders_done(
        sender,
        Some(format!("review-ready {sha}")),
    )])
}

pub fn merged_base(sender: &Sender, merged: &MergedBase) -> Events {
    let mut check = Check::new("merged-base");
    builders_only(&mut check, sender);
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

/// `problems` gets each problem that logs the PR all the same.
pub fn pr(context: &Context<'_>, task: &TaskId, pr: &Pr, problems: &mut Vec<String>) -> Events {
    let mut check = Check::new("pr");
    let url = check.filled("url", &pr.url);
    let parsed = pr_url(url);
    if !url.is_empty() && parsed.is_none() {
        check.refuse(format!(
            "the pr report's url is a PR's full url, {GITHUB}<owner>/<repo>/pull/<number>; got '{url}'"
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
        return Err(vec![format!("the pr report's url '{url}' is no PR url")]);
    };
    let moves = RepoMoves::embedded();
    let repo = moves.canonical_repo(repo);
    let events = task_events(context, task, moves)?;
    let project = project_of(context, task, &events, &repo, url)?;
    let read = context
        .vcs
        .pr(&format!("{GITHUB}{repo}/pull/{number}"))
        .map_err(|error| vec![unread(url, &error)])?;
    if !is_sha(&read.head_sha) {
        return Err(vec![format!(
            "cannot read {url} on GitHub (its head '{}' is not a sha of 7 to 40 hex digits), so the pr report logged nothing",
            read.head_sha
        )]);
    }
    if read.head_branch.is_empty() {
        return Err(vec![format!(
            "cannot read {url} on GitHub (it gives no head branch), so the pr report logged nothing"
        )]);
    }
    let renamed = (read.head_branch != task_branch(&events, &project))
        .then(|| renamed(task, &project, &read.head_branch))
        .transpose()?;
    let mut logged: Vec<(&'static str, Fields)> =
        carried(context, task, &events, &project, problems)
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

fn builders_only(check: &mut Check, sender: &Sender) {
    if sender.role != "builder" {
        check.refuse(format!(
            "the {} report is a builder's, but its sender is a {} ({})",
            check.kind(),
            sender.role,
            sender.session
        ));
    }
}

fn builders_done(sender: &Sender, report: Option<String>) -> (&'static str, Fields) {
    let mut done = fields([
        ("role", text_value("builder")),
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

fn is_sha(text: &str) -> bool {
    (7..=40).contains(&text.len())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn pr_url(url: &str) -> Option<(&str, u64)> {
    let rest = url.strip_prefix(GITHUB)?;
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    let mut parts = rest.split('/');
    let (owner, name, pull, number) = (parts.next()?, parts.next()?, parts.next()?, parts.next()?);
    let word = |part: &str| !part.is_empty() && !part.contains(char::is_whitespace);
    let digits = !number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit());
    if parts.next().is_some() || !word(owner) || !word(name) || pull != "pull" || !digits {
        return None;
    }
    let repo = &rest[..owner.len() + 1 + name.len()];
    Some((repo, number.parse().ok()?))
}

fn unread(url: &str, error: &Error) -> String {
    match error.class {
        Class::Unavailable => format!(
            "GitHub is out of reach ({error}), so the pr report of {url} logged nothing; report it again"
        ),
        Class::Refused => format!("{error}, so the pr report logged nothing"),
        Class::Conflict | Class::Bug => {
            format!("cannot read {url} on GitHub ({error}), so the pr report logged nothing")
        }
    }
}

fn task_events(
    context: &Context<'_>,
    task: &TaskId,
    moves: &RepoMoves,
) -> Result<Vec<Value>, Vec<String>> {
    let path = ledger_path(context.home);
    let bytes = context
        .platform
        .read(&path)
        .map_err(|error| {
            vec![format!(
                "cannot read the ledger, so the pr report logged nothing: {error}"
            )]
        })?
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(&bytes)
        .lines()
        .filter_map(|line| serde_json::from_str::<Value>(line).ok())
        .filter(|event| event.get("task").and_then(Value::as_str) == Some(task.as_str()))
        .map(|event| moves.canonical_event(&event))
        .collect())
}

fn project_of(
    context: &Context<'_>,
    task: &TaskId,
    events: &[Value],
    repo: &str,
    url: &str,
) -> Result<String, Vec<String>> {
    let mut projects: Vec<&str> = Vec::new();
    for event in events {
        if matches!(kind(event), "opened" | "worktree-added")
            && let Some(project) = event.get("project").and_then(Value::as_str)
            && !projects.contains(&project)
        {
            projects.push(project);
        }
    }
    let moves = RepoMoves::embedded();
    let mut names = Vec::new();
    for project in projects {
        let theirs = child(context, "team-project", &[project, "repo"]).map_err(|why| {
            vec![format!(
                "cannot read {project}'s repo ({why}), so the pr report logged nothing"
            )]
        })?;
        let theirs = theirs.trim_end_matches('\n');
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
    }])
}

fn task_branch<'event>(events: &'event [Value], project: &str) -> &'event str {
    events
        .iter()
        .rfind(|event| {
            matches!(kind(event), "opened" | "worktree-added" | "branch-renamed")
                && event.get("project").and_then(Value::as_str) == Some(project)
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
    branch.match_indices(task).any(|(at, _)| {
        let before = branch[..at].chars().next_back();
        let after = branch[at + task.len()..].chars().next();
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
    problems: &mut Vec<String>,
) -> Vec<String> {
    let tickets =
        match child(context, "team-tickets", &[task.as_str(), "--json"]).and_then(|text| {
            serde_json::from_str::<Vec<Value>>(&text).map_err(|error| error.to_string())
        }) {
            Ok(tickets) => tickets,
            Err(why) => {
                problems.push(format!(
                    "teamd cannot read {}'s tickets ({why}), so its PR carries no ticket",
                    task.as_str()
                ));
                return Vec::new();
            }
        };
    let mine: Vec<&Value> = tickets
        .iter()
        .filter(|ticket| ticket.get("project").and_then(Value::as_str) == Some(project))
        .collect();
    let open: Vec<String> = mine
        .iter()
        .filter(|ticket| has_open_box(context, ticket))
        .map(|ticket| rendered(ticket.get("ticket").unwrap_or(&Value::Null)))
        .collect();
    let phases_left = events
        .iter()
        .rfind(|event| {
            kind(event) == "merged"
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
        .map(|ticket| field(ticket, "phase"))
        .filter(|phase| phases_left.is_none_or(|left| left.contains(phase)))
        .min_by(|one, other| jq_order(one, other))
        .unwrap_or(&Value::Null);
    mine.iter()
        .filter(|ticket| {
            field(ticket, "phase") == phase
                && !matches!(
                    field(ticket, "state").as_str(),
                    Some("done" | "built" | "running")
                )
                && !open
                    .iter()
                    .any(|number| field(ticket, "ticket").as_str() == Some(number.as_str()))
        })
        .map(|ticket| rendered(field(ticket, "ticket")))
        .collect()
}

fn has_open_box(context: &Context<'_>, ticket: &Value) -> bool {
    let Some(file) = ticket.get("file").and_then(Value::as_str) else {
        return false;
    };
    let Ok(Some(bytes)) = context.platform.read(std::path::Path::new(file)) else {
        return false;
    };
    let mut fenced = false;
    for line in String::from_utf8_lossy(&bytes).lines() {
        let line = line.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
        if line.starts_with("```") || line.starts_with("~~~") {
            fenced = !fenced;
        } else if !fenced && opens_a_box(line) {
            return true;
        }
    }
    false
}

fn opens_a_box(line: &str) -> bool {
    let after_marker = if let Some(rest) = line.strip_prefix(['-', '*', '+']) {
        rest
    } else {
        let digits = line.len()
            - line
                .trim_start_matches(|letter: char| letter.is_ascii_digit())
                .len();
        match line[digits..].strip_prefix(['.', ')']) {
            Some(rest) if digits > 0 => rest,
            Some(_) | None => return false,
        }
    };
    let spaced = after_marker.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
    spaced.len() < after_marker.len() && spaced.starts_with("[ ]")
}

fn field<'ticket>(ticket: &'ticket Value, name: &str) -> &'ticket Value {
    ticket.get(name).unwrap_or(&Value::Null)
}

fn rendered(value: &Value) -> String {
    value
        .as_str()
        .map_or_else(|| value.to_string(), str::to_owned)
}

fn jq_order(one: &Value, other: &Value) -> Ordering {
    fn rank(value: &Value) -> u8 {
        match value {
            Value::Null => 0,
            Value::Bool(false) => 1,
            Value::Bool(true) => 2,
            Value::Number(_) => 3,
            Value::String(_) => 4,
            Value::Array(_) => 5,
            Value::Object(_) => 6,
        }
    }
    match (one, other) {
        (Value::Number(one), Value::Number(other)) => one
            .as_f64()
            .partial_cmp(&other.as_f64())
            .unwrap_or(Ordering::Equal),
        (Value::String(one), Value::String(other)) => one.cmp(other),
        _ => rank(one).cmp(&rank(other)),
    }
}

fn kind(event: &Value) -> &str {
    event.get("event").and_then(Value::as_str).unwrap_or("")
}

fn child(context: &Context<'_>, script: &str, args: &[&str]) -> Result<String, String> {
    let program = context.code.join("bin").join(script);
    let mut spec = ProcessSpec::new(&program).args(args.iter().copied());
    spec.environment
        .push(("TEAM_HOME".into(), context.home.as_os_str().to_owned()));
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let child = context
        .platform
        .spawn(&spec)
        .map_err(|error| error.to_string())?;
    let finished = context
        .platform
        .finish(child, Some(CHILD_LIMIT))
        .map_err(|error| error.to_string())?;
    match finished.status {
        Some(status) if status.success() => Ok(finished.stdout),
        Some(_) => Err(finished
            .stderr
            .lines()
            .find(|line| !line.trim().is_empty())
            .map_or_else(|| format!("{script} failed"), str::to_owned)),
        None => Err(format!(
            "{script} did not finish within {} seconds",
            CHILD_LIMIT.as_secs()
        )),
    }
}
