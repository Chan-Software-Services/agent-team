use std::fmt::Write;

use team_api::client::Client;
use team_api::wire::{Activity, Life, NamedSession, Running, SessionsAnswer};
use team_model::error::Error;
use team_platform::Platform;

use crate::status::json_line;

pub fn run(platform: &dyn Platform, json: bool) -> Result<String, Error> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.sessions()?;
    if json {
        return json_line(&client, &answer);
    }
    Ok(lines(&answer))
}

#[must_use]
pub fn lines(answer: &SessionsAnswer) -> String {
    let mut text = String::new();
    for row in &answer.sessions {
        let _infallible = writeln!(
            text,
            "{} {} {} {}",
            row.name,
            row.session,
            life(row.life),
            seen(row.activity, row.quiet, row.running.as_deref())
        );
    }
    for named in [&answer.coordinator, &answer.assistant] {
        let _infallible = writeln!(text, "{}", named_line(named));
    }
    text
}

fn named_line(named: &NamedSession) -> String {
    format!(
        "{} {} {}",
        named.name,
        named.session.as_deref().unwrap_or("-"),
        seen(named.activity, named.quiet, named.running.as_deref())
    )
}

fn seen(activity: Activity, quiet: Option<u64>, running: Option<&[Running]>) -> String {
    let mut parts = vec![activity_name(activity).to_owned()];
    if let Some(quiet) = quiet {
        parts.push(format!("quiet {quiet}s"));
    }
    if let Some(calls) = running.filter(|calls| !calls.is_empty()) {
        let calls: Vec<String> = calls
            .iter()
            .map(|call| format!("{} {}s", call.tool, call.seconds))
            .collect();
        parts.push(format!("running {}", calls.join(", ")));
    }
    parts.join(", ")
}

const fn life(life: Life) -> &'static str {
    match life {
        Life::Launched => "launched",
        Life::Resumed => "resumed",
        Life::Stowed => "stowed",
        Life::Ended => "ended",
    }
}

const fn activity_name(activity: Activity) -> &'static str {
    match activity {
        Activity::Busy => "busy",
        Activity::Idle => "idle",
        Activity::Stalled => "stalled",
        Activity::WaitingOnPermission => "waiting-on-permission",
        Activity::Gone => "gone",
    }
}

#[cfg(test)]
mod tests {
    use team_api::wire::{CallLimit, SessionRow};

    use super::*;

    fn named(name: &str) -> NamedSession {
        NamedSession {
            name: name.to_owned(),
            session: None,
            activity: Activity::Gone,
            quiet: None,
            running: None,
        }
    }

    fn call(tool: &str, seconds: u64) -> Running {
        Running {
            tool: tool.to_owned(),
            command: None,
            limit: Some(CallLimit::Gate),
            background: true,
            since: "2026-12-04T10:00:00Z".to_owned(),
            seconds,
            subagent: false,
        }
    }

    #[test]
    fn lines_name_each_life_and_activity_and_list_every_running_call() {
        let rows = [
            (Life::Launched, Activity::Idle, Some(0), Some(vec![])),
            (
                Life::Resumed,
                Activity::Stalled,
                Some(4000),
                Some(vec![call("Bash", 3100), call("Agent", 9)]),
            ),
            (Life::Stowed, Activity::Busy, None, None),
            (Life::Ended, Activity::WaitingOnPermission, Some(5), None),
        ];
        let answer = SessionsAnswer {
            sessions: rows
                .into_iter()
                .enumerate()
                .map(|(index, (life, activity, quiet, running))| SessionRow {
                    task: "T9".to_owned(),
                    name: format!("T9-builder-0{index}"),
                    session: format!("{index}{index}{index}{index}aaaa"),
                    role: "builder".to_owned(),
                    ticket: Some(format!("0{index}")),
                    worktree: "/w".to_owned(),
                    life,
                    activity,
                    quiet,
                    running,
                })
                .collect(),
            coordinator: NamedSession {
                session: Some("ffff0000".to_owned()),
                activity: Activity::Busy,
                quiet: Some(1),
                running: Some(vec![call("Read", 1)]),
                ..named("coordinator")
            },
            assistant: named("assistant"),
        };
        assert_eq!(
            lines(&answer),
            "\
T9-builder-00 0000aaaa launched idle, quiet 0s
T9-builder-01 1111aaaa resumed stalled, quiet 4000s, running Bash 3100s, Agent 9s
T9-builder-02 2222aaaa stowed busy
T9-builder-03 3333aaaa ended waiting-on-permission, quiet 5s
coordinator ffff0000 busy, quiet 1s, running Read 1s
assistant - gone
"
        );
    }

    #[test]
    fn lines_with_no_task_session_name_only_the_coordinator_and_the_assistant() {
        let answer = SessionsAnswer {
            sessions: Vec::new(),
            coordinator: named("coordinator"),
            assistant: named("assistant"),
        };
        assert_eq!(lines(&answer), "coordinator - gone\nassistant - gone\n");
    }
}
