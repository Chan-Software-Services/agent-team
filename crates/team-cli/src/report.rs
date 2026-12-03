use std::fmt::Write;

use serde_json::Value;
use team_api::client::Client;
use team_api::wire::ReportShowAnswer;
use team_model::error::Error;
use team_model::ids::TaskId;
use team_model::report::Outcome;
use team_platform::Platform;

use crate::status::json_line;

pub fn show(platform: &dyn Platform, task: &TaskId, id: &str, json: bool) -> Result<String, Error> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.report_show(task, id)?;
    if json {
        return json_line(&client, &answer);
    }
    Ok(lines(&answer))
}

#[must_use]
pub fn lines(answer: &ReportShowAnswer) -> String {
    let report = &answer.report;
    let fields = serde_json::to_value(&report.body)
        .ok()
        .and_then(|body| body.get("fields").cloned())
        .unwrap_or(Value::Null);
    let session = report.session_id.as_ref().map_or_else(
        || report.session.clone(),
        |session_id| format!("{}, session id {session_id}", report.session),
    );
    let mut rows = vec![
        ("report", report.id.clone()),
        ("task", report.task.clone()),
        ("session", session),
        ("at", report.at.clone()),
        ("kind", report.body.kind().to_owned()),
        ("fields", fields.to_string()),
    ];
    match &answer.verdict {
        None => rows.push(("verdict", "none yet: teamd has not handled it".to_owned())),
        Some(verdict) => {
            let outcome = match verdict.outcome {
                Outcome::Recorded => "recorded",
                Outcome::Refused => "refused",
            };
            rows.push(("verdict", outcome.to_owned()));
            rows.extend(
                verdict
                    .events
                    .iter()
                    .map(|event| ("event", event.to_string())),
            );
            rows.extend(
                verdict
                    .pending
                    .iter()
                    .map(|event| ("pending", event.to_string())),
            );
            rows.extend(
                verdict
                    .problems
                    .iter()
                    .map(|problem| ("problem", problem.clone())),
            );
            rows.push(("next", verdict.next.clone()));
        }
    }
    let mut text = String::new();
    for (label, value) in rows {
        let _infallible = writeln!(text, "{:<10}{value}", format!("{label}:"));
    }
    text
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use team_model::report::{Body, Paused, Report, Verdict};

    use super::*;

    fn answer(session_id: Option<&str>, verdict: Option<Verdict>) -> ReportShowAnswer {
        ReportShowAnswer {
            report: Report {
                id: "20261204T101500Z-0a1b2c".to_owned(),
                task: "T9".to_owned(),
                session: "T9-builder-03".to_owned(),
                session_id: session_id.map(str::to_owned),
                body: Body::Paused(Paused {
                    why: "the base moved".to_owned(),
                }),
                at: "2026-12-04T10:15:00Z".to_owned(),
            },
            verdict,
        }
    }

    fn verdict(outcome: Outcome, events: usize, problems: &[&str]) -> Verdict {
        Verdict {
            id: "20261204T101500Z-0a1b2c".to_owned(),
            outcome,
            events: (0..events)
                .map(|index| json!({"kind": "paused", "n": index}))
                .collect(),
            pending: vec![json!({"kind": "answer"})],
            problems: problems
                .iter()
                .map(|problem| (*problem).to_owned())
                .collect(),
            next: "team-next T9 --report 20261204T101500Z-0a1b2c".to_owned(),
        }
    }

    #[test]
    fn lines_give_the_report_then_its_verdict_one_line_an_event_and_a_problem() {
        assert_eq!(
            lines(&answer(
                Some("abcd1234-0000"),
                Some(verdict(Outcome::Recorded, 2, &[]))
            )),
            "\
report:   20261204T101500Z-0a1b2c
task:     T9
session:  T9-builder-03, session id abcd1234-0000
at:       2026-12-04T10:15:00Z
kind:     paused
fields:   {\"why\":\"the base moved\"}
verdict:  recorded
event:    {\"kind\":\"paused\",\"n\":0}
event:    {\"kind\":\"paused\",\"n\":1}
pending:  {\"kind\":\"answer\"}
next:     team-next T9 --report 20261204T101500Z-0a1b2c
"
        );
        let refused = lines(&answer(
            None,
            Some(verdict(Outcome::Refused, 0, &["one", "two"])),
        ));
        assert!(
            refused.contains(
                "session:  T9-builder-03\n\
                 at:"
            ) && refused.contains("verdict:  refused\npending:  {\"kind\":\"answer\"}\nproblem:  one\nproblem:  two\nnext:"),
            "{refused}"
        );
    }

    #[test]
    fn lines_of_a_report_teamd_has_not_handled_say_so() {
        assert!(lines(&answer(None, None)).ends_with(
            "fields:   {\"why\":\"the base moved\"}\nverdict:  none yet: teamd has not handled it\n"
        ));
    }
}
