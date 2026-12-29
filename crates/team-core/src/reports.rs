pub mod builder;
pub mod facts;
pub mod intake;
pub mod recorded;
pub mod reviewer;
pub mod simple;

use std::path::Path;

use serde_json::{Map, Value};
use team_model::authority::reporters;
use team_model::error::Error;
use team_model::ids::TaskId;
use team_model::report::Body;
use team_model::role::Role;
use team_model::session::TaskSession;
use team_platform::Platform;
use team_vcs::vcs::Vcs;

use crate::held::Held;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sender {
    pub role: Role,
    pub session: String,
}

pub struct Context<'a> {
    pub platform: &'a dyn Platform,
    pub held: &'a Held,
    pub home: &'a Path,
    pub code: &'a Path,
    pub vcs: &'a dyn Vcs,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Unlogged {
    Refused(Vec<String>),
    Later(Error),
}

impl From<Vec<String>> for Unlogged {
    fn from(problems: Vec<String>) -> Self {
        Self::Refused(problems)
    }
}

pub fn events(
    context: &Context<'_>,
    task: &TaskId,
    sender: &Sender,
    body: &Body,
) -> Result<Vec<Value>, Unlogged> {
    let events = match body {
        Body::Question(question) => simple::question(sender, question),
        Body::Blocked(blocked) => simple::blocked(sender, blocked),
        Body::AllowedWay(allowed) => simple::allowed_way(sender, allowed),
        Body::NeedToolkit(need) => simple::need_toolkit(sender, need),
        Body::Paused(paused) => simple::paused(sender, paused),
        Body::Failed(failed) => simple::failed(failed),
        Body::Injection(injection) => simple::injection(sender, injection),
        Body::TicketDone(done) => {
            return Ok(values(
                task,
                builder::ticket_done(context, task, sender, done)?,
            ));
        }
        Body::ReviewReady(ready) => builder::review_ready(sender, ready),
        Body::MergedBase(merged) => builder::merged_base(sender, merged),
        Body::Pr(pr) => return Ok(values(task, builder::pr(context, task, pr)?)),
        Body::Verdict(_) => Err(vec![
            "the verdict report is checked with the reviewer's facts, which teamd reads".to_owned(),
        ]),
        Body::Gate(gate) => reviewer::gate(gate),
        Body::Done(done) => reviewer::done(sender, done),
    }?;
    Ok(values(task, events))
}

fn values(task: &TaskId, events: Vec<(&'static str, Fields)>) -> Vec<Value> {
    events
        .into_iter()
        .map(|(event, fields)| event_value(task, event, fields))
        .collect()
}

pub(crate) fn event_value(task: &TaskId, event: &str, fields: Fields) -> Value {
    let mut object = Map::new();
    object.insert("task".to_owned(), Value::from(task.as_str()));
    object.insert("event".to_owned(), Value::from(event));
    object.extend(fields);
    Value::Object(object)
}

pub type Fields = Vec<(String, Value)>;

pub fn wrong_sender(kind: &str, launch: &TaskSession) -> Option<String> {
    let roles = reporters(kind);
    if roles.contains(&launch.role) {
        return None;
    }
    let owners = roles
        .iter()
        .map(|role| role.word())
        .collect::<Vec<_>>()
        .join(" or ");
    Some(if kind == "verdict" {
        format!(
            "the verdict report is a {owners}'s, and {} ({}) is the task's {}",
            launch.name(),
            launch.session,
            launch.role
        )
    } else {
        format!(
            "the {kind} report is a {owners}'s, but its sender is a {} ({})",
            launch.role, launch.session
        )
    })
}

pub(crate) const PULL_HOST: &str = "https://github.com/";

pub(crate) fn is_sha(text: &str) -> bool {
    (7..=40).contains(&text.len())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

pub(crate) fn pr_url(url: &str) -> Option<(&str, &str)> {
    let rest = url.strip_prefix(PULL_HOST)?;
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    let mut parts = rest.split('/');
    let (owner, name, pull, number) = (parts.next()?, parts.next()?, parts.next()?, parts.next()?);
    let word = |part: &str| !part.is_empty() && !part.contains(char::is_whitespace);
    let digits = !number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit());
    if parts.next().is_some() || !word(owner) || !word(name) || pull != "pull" || !digits {
        return None;
    }
    let (repo, _) = rest.split_at_checked(owner.len() + 1 + name.len())?;
    Some((repo, number))
}

#[cfg(test)]
mod tests {
    use super::pr_url;

    #[test]
    fn a_pr_url_is_a_github_pull_with_a_number_and_a_trailing_slash_is_taken() {
        assert_eq!(
            pr_url("https://github.com/acme/tool/pull/12"),
            Some(("acme/tool", "12"))
        );
        assert_eq!(
            pr_url("https://github.com/acme/tool/pull/12/"),
            Some(("acme/tool", "12"))
        );
    }

    #[test]
    fn a_pr_url_with_an_extra_segment_a_non_digit_number_or_a_whitespace_owner_is_refused() {
        for url in [
            "https://github.com/acme/tool/pull/12/files",
            "https://github.com/acme/tool/pull/1x",
            "https://github.com/acme/tool/pull/",
            "https://github.com/a cme/tool/pull/12",
            "https://github.com//tool/pull/12",
            "https://github.com/acme/tool/issues/12",
            "http://github.com/acme/tool/pull/12",
        ] {
            assert_eq!(pr_url(url), None, "{url}");
        }
    }
}
