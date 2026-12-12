use std::fmt::Write;

use team_api::client::{Client, ClientError};
use team_api::wire::ReportShowAnswer;
use team_model::ids::TaskId;
use team_platform::Platform;

use crate::status::json_line;

pub fn show(
    platform: &dyn Platform,
    task: &TaskId,
    id: &str,
    json: bool,
) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.report_show(task, id)?;
    if json {
        return json_line(&client, &answer);
    }
    Ok(lines(&answer))
}

#[must_use]
pub fn lines(answer: &ReportShowAnswer) -> String {
    let session = answer.name.as_ref().map_or_else(
        || answer.session.clone(),
        |name| format!("{name}, session {}", answer.session),
    );
    let mut rows = vec![
        ("report", answer.id.clone()),
        ("task", answer.task.clone()),
        ("session", session),
        ("at", answer.at.clone()),
        ("kind", answer.kind.clone()),
    ];
    rows.extend(
        answer
            .events
            .iter()
            .map(|event| ("event", event.to_string())),
    );
    rows.extend(
        answer
            .pending
            .iter()
            .map(|event| ("pending", event.to_string())),
    );
    if let Some(target) = &answer.target {
        rows.push(("target", target.clone()));
    }
    rows.push(("next", answer.next.clone()));
    let mut text = String::new();
    for (label, value) in rows {
        let _infallible = writeln!(text, "{:<10}{value}", format!("{label}:"));
    }
    text
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    const ID: &str = "20261204T101500Z-0a1b2c";

    fn answer(name: Option<&str>) -> ReportShowAnswer {
        ReportShowAnswer {
            id: ID.to_owned(),
            task: "T9".to_owned(),
            kind: "paused".to_owned(),
            session: "abcd1234".to_owned(),
            name: name.map(str::to_owned),
            at: "2026-12-04T10:15:00Z".to_owned(),
            events: vec![
                json!({"event": "paused", "n": 0, "task": "T9"}),
                json!({"event": "paused", "n": 1, "task": "T9"}),
            ],
            pending: Vec::new(),
            target: None,
            next: format!("team-next T9 --report {ID}"),
        }
    }

    #[test]
    fn lines_give_the_report_its_sender_and_one_line_an_event() {
        assert_eq!(
            lines(&answer(Some("T9-builder-03"))),
            format!(
                "\
report:   {ID}
task:     T9
session:  T9-builder-03, session abcd1234
at:       2026-12-04T10:15:00Z
kind:     paused
event:    {{\"event\":\"paused\",\"n\":0,\"task\":\"T9\"}}
event:    {{\"event\":\"paused\",\"n\":1,\"task\":\"T9\"}}
next:     team-next T9 --report {ID}
"
            )
        );
    }

    #[test]
    fn lines_of_a_report_no_known_launch_sent_give_the_session_alone() {
        assert!(
            lines(&answer(None)).contains("task:     T9\nsession:  abcd1234\nat:"),
            "{}",
            lines(&answer(None))
        );
    }

    #[test]
    fn lines_of_a_verdict_give_a_pending_line_each_and_its_target() {
        let mut verdict = answer(Some("T9-reviewer"));
        verdict.kind = "verdict".to_owned();
        verdict.pending = vec![json!({"event": "review", "task": "T9", "verdict": "clean"})];
        verdict.target = Some("/records/T9/review-1.md".to_owned());
        assert!(
            lines(&verdict).ends_with(&format!(
                "pending:  {{\"event\":\"review\",\"task\":\"T9\",\"verdict\":\"clean\"}}\n\
                 target:   /records/T9/review-1.md\n\
                 next:     team-next T9 --report {ID}\n"
            )),
            "{}",
            lines(&verdict)
        );
    }
}
