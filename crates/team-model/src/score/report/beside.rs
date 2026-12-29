use std::collections::BTreeSet;

use super::super::{Outcome, RULE_ANOTHER_VERDICT_AGAINST, RULE_JUDGE_DID_NOT_AGREE, differed};
use super::{destination, heading, share, table};
use crate::cases::Answer;
use crate::consult::{Judgement, Label, Margin, Record, Stronger};
use crate::decider::Route;

const NORMAL_95_TWO_SIDED: f64 = 1.959_964;

pub(super) fn tables(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    differed_table(outcomes, lines);
    price_table(outcomes, lines);
    agreement(outcomes, lines);
    close_table(outcomes, lines);
    against_table(outcomes, lines);
    replaces_table(outcomes, lines);
    plans_table(outcomes, lines);
}

pub(super) fn daniel(outcome: &Outcome<'_>) -> String {
    match outcome.case.daniel {
        Answer::Label(label) => label.to_string(),
        Answer::Other => "other".to_owned(),
        Answer::Unrecorded => "-".to_owned(),
    }
}

fn differed_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Cases Daniel differed on",
        ["case", "Daniel", "recommended", "to", "rule"],
        outcomes
            .iter()
            .filter(|outcome| differed(outcome.case))
            .map(|outcome| {
                let [to, rule, _] = destination(outcome);
                [
                    outcome.case.id.clone(),
                    daniel(outcome),
                    outcome.case.recommended.to_string(),
                    to,
                    rule,
                ]
            }),
    );
}

fn price_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Decided otherwise than Daniel",
        ["case", "decided", "Daniel"],
        outcomes
            .iter()
            .filter(|outcome| outcome.decided() && differed(outcome.case))
            .map(|outcome| {
                [
                    outcome.case.id.clone(),
                    outcome.case.recommended.to_string(),
                    daniel(outcome),
                ]
            }),
    );
}

fn taken(outcomes: &[Outcome<'_>], among: impl Fn(&Outcome<'_>) -> bool) -> (usize, usize) {
    let answered: Vec<&Outcome<'_>> = outcomes
        .iter()
        .filter(|outcome| outcome.case.daniel != Answer::Unrecorded && among(outcome))
        .collect();
    let taken = answered
        .iter()
        .filter(|outcome| !differed(outcome.case))
        .count();
    (taken, answered.len())
}

fn wilson_lower_bound(found: usize, of: usize) -> String {
    if of == 0 {
        return "none".to_owned();
    }
    let whole = |count: usize| u32::try_from(count).map_or(f64::from(u32::MAX), f64::from);
    let (total, squared) = (whole(of), NORMAL_95_TWO_SIDED.powi(2));
    let rate = whole(found) / total;
    let spread = NORMAL_95_TWO_SIDED
        * (rate * (1.0 - rate) / total + squared / (4.0 * total * total)).sqrt();
    let bound = (rate + squared / (2.0 * total) - spread) / (1.0 + squared / total);
    format!("{:.0}%", bound.max(0.0) * 100.0)
}

fn agreement(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    heading(lines, "Agreement with Daniel");
    let (found, of) = taken(outcomes, |outcome| outcome.decided());
    lines.push(format!(
        "Daniel took the judge's choice on {} that the decider would have decided, 95% Wilson \
         lower bound {}",
        share(found, of),
        wilson_lower_bound(found, of)
    ));
    let (found, of) = taken(outcomes, |_| true);
    lines.push(format!(
        "Daniel took the recommendation on {} of all cases",
        share(found, of)
    ));
    let (found, of) = taken(outcomes, |outcome| outcome.went);
    lines.push(format!(
        "Daniel took the recommendation on {} of those the classifier sent to the judge",
        share(found, of)
    ));
}

fn close_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Decided on a close margin",
        ["case", "Daniel"],
        outcomes
            .iter()
            .filter(|outcome| match outcome.route {
                Route::Judge { close, .. } => close,
                Route::Daniel { .. } => false,
            })
            .map(|outcome| [outcome.case.id.clone(), daniel(outcome)]),
    );
}

fn decision(outcome: &Outcome<'_>, id: &str) -> String {
    outcome
        .judged
        .iter()
        .filter_map(|record| record.packet.grounds())
        .flat_map(|grounds| grounds.entries)
        .find(|entry| entry.id == id)
        .map_or_else(|| id.to_owned(), |entry| format!("{id}: {}", entry.text))
}

fn against_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Decided against a decision of Daniel's",
        ["case", "decision"],
        outcomes.iter().filter_map(|outcome| match &outcome.route {
            Route::Daniel { .. } => None,
            Route::Judge { replaces, .. } => (!replaces.is_empty()).then(|| {
                let decisions: Vec<String> =
                    replaces.iter().map(|id| decision(outcome, id)).collect();
                [outcome.case.id.clone(), decisions.join("; ")]
            }),
        }),
    );
}

fn kept_by_its_replaces(rule: u8, recommended: Label, record: &Record) -> bool {
    match record.verdict.judgement() {
        Judgement::Choose { ranking, margin } => {
            let close = match margin {
                Margin::Close => true,
                Margin::Clear => false,
            };
            ranking.first().copied().map(Label::Option) == Some(recommended)
                && (rule == RULE_JUDGE_DID_NOT_AGREE
                    || rule == RULE_ANOTHER_VERDICT_AGAINST && close)
        }
        Judgement::Audit { stronger } => match stronger {
            Stronger::Claim => {
                rule == RULE_JUDGE_DID_NOT_AGREE || rule == RULE_ANOTHER_VERDICT_AGAINST
            }
            Stronger::Negation | Stronger::Neither => false,
        },
        Judgement::Classify(_) | Judgement::Unreadable => false,
    }
}

fn replaces_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    let sent: Vec<[String; 3]> = outcomes
        .iter()
        .filter_map(|outcome| match outcome.route {
            Route::Judge { .. } => None,
            Route::Daniel { rule, .. } => {
                let replaced: BTreeSet<&str> = outcome
                    .judged
                    .iter()
                    .filter(|record| kept_by_its_replaces(rule, outcome.case.recommended, record))
                    .filter_map(|record| record.verdict.replaces())
                    .flatten()
                    .collect();
                let replaced: Vec<&str> = replaced.into_iter().collect();
                (!replaced.is_empty()).then(|| {
                    [
                        outcome.case.id.clone(),
                        rule.to_string(),
                        replaced.join(", "),
                    ]
                })
            }
        })
        .collect();
    let count = sent.len();
    table(
        lines,
        "Sent to Daniel by a replaces line",
        ["case", "rule", "replaces"],
        sent,
    );
    if count > 0 {
        lines.push(String::new());
        lines.push(format!("in all: {count}"));
    }
}

fn plans_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Plans Daniel changed or refused",
        ["case", "to", "rule"],
        outcomes
            .iter()
            .filter(|outcome| outcome.case.is_plan() && differed(outcome.case))
            .map(|outcome| {
                let [to, rule, _] = destination(outcome);
                [outcome.case.id.clone(), to, rule]
            }),
    );
}
