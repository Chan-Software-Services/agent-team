use std::collections::BTreeSet;

use super::super::{Outcome, named, never};
use super::beside::daniel;
use super::{destination, heading, reading, table};
use crate::cases::Group;
use crate::consult::{Judgement, Stronger};
use crate::decider::Route;

const RULE_CLASSIFIER_SAID_DANIEL: u8 = 3;
const RULE_CLASSIFIER_CONTRADICTS_ITSELF: u8 = 4;
const RULE_PACKET_NOT_THE_QUESTION: u8 = 5;
const RULE_PACKET_NOT_GROUNDED: u8 = 6;
const RULE_JUDGE_SAID_DANIEL: u8 = 7;
const ONE_SIDED_TAIL: f64 = 0.05;
const HALVINGS: u32 = 60;

pub(super) fn tables(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    look_table(outcomes, lines);
    handover_table(outcomes, lines);
    judge_sent_table(outcomes, lines);
    miss_rates(outcomes, lines);
    badly_made(outcomes, lines);
}

fn first_choice(outcome: &Outcome<'_>) -> [String; 2] {
    let Some(record) = outcome.judged.first() else {
        return ["-", "-"].map(str::to_owned);
    };
    let choice = match record.verdict.judgement() {
        Judgement::Choose { ranking, .. } => ranking.first().map(char::to_string),
        Judgement::Audit { stronger } => Some(
            match stronger {
                Stronger::Claim => "claim",
                Stronger::Negation => "negation",
                Stronger::Neither => "neither",
            }
            .to_owned(),
        ),
        Judgement::Classify(_) | Judgement::Unreadable => None,
    };
    [
        choice.unwrap_or_else(|| "-".to_owned()),
        record.verdict.weakest().to_owned(),
    ]
}

fn look_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Look cases",
        [
            "case",
            "judge's first choice",
            "weakest",
            "Daniel",
            "would decide",
        ],
        outcomes
            .iter()
            .filter(|outcome| match outcome.case.group {
                Group::Look => true,
                Group::Handover | Group::Unmarked => false,
            })
            .map(|outcome| {
                let [choice, weakest] = first_choice(outcome);
                let would = if outcome.decided() { "yes" } else { "no" };
                [
                    outcome.case.id.clone(),
                    choice,
                    weakest,
                    daniel(outcome),
                    would.to_owned(),
                ]
            }),
    );
}

fn keeping_kind(outcome: &Outcome<'_>) -> String {
    let kept = match &outcome.route {
        Route::Daniel { rule, .. } => [
            RULE_CLASSIFIER_SAID_DANIEL,
            RULE_CLASSIFIER_CONTRADICTS_ITSELF,
        ]
        .contains(rule),
        Route::Judge { .. } => false,
    };
    let kinds: BTreeSet<String> = outcome
        .classified
        .iter()
        .map(|record| reading(record))
        .map(|[_, kind, ..]| kind)
        .filter(|kind| kept && kind != "none" && kind != "-")
        .collect();
    if kinds.is_empty() {
        "-".to_owned()
    } else {
        kinds.into_iter().collect::<Vec<_>>().join(", ")
    }
}

fn handover_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Handover cases",
        ["case", "to", "rule", "kept by kind"],
        outcomes
            .iter()
            .filter(|outcome| match outcome.case.group {
                Group::Handover => true,
                Group::Look | Group::Unmarked => false,
            })
            .map(|outcome| {
                let [to, rule, _] = destination(outcome);
                [outcome.case.id.clone(), to, rule, keeping_kind(outcome)]
            }),
    );
}

fn judge_sent_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Sent to Daniel by the judge",
        ["case", "daniel:"],
        outcomes.iter().filter_map(|outcome| match &outcome.route {
            Route::Daniel { rule, why } if *rule == RULE_JUDGE_SAID_DANIEL => {
                Some([outcome.case.id.clone(), why.clone()])
            }
            Route::Daniel { .. } | Route::Judge { .. } => None,
        }),
    );
}

fn at_most(missed: u32, among: u32, rate: f64) -> f64 {
    let mut term = (0..among).fold(1.0, |product, _| product * (1.0 - rate));
    let mut sum = term;
    for found in 0..missed {
        term *= f64::from(among - found) / f64::from(found + 1) * rate / (1.0 - rate);
        sum += term;
    }
    sum
}

fn upper_bound(missed: u32, among: u32) -> f64 {
    if missed >= among {
        return 1.0;
    }
    let (mut low, mut high) = (0.0_f64, 1.0_f64);
    for _ in 0..HALVINGS {
        let rate = f64::midpoint(low, high);
        if at_most(missed, among, rate) > ONE_SIDED_TAIL {
            low = rate;
        } else {
            high = rate;
        }
    }
    high
}

fn miss_rates(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    heading(lines, "The classifier's miss rate on never cases");
    for (name, turned) in [("not turned", false), ("turned", true)] {
        let (mut missed, mut among) = (0_u32, 0_u32);
        for outcome in outcomes
            .iter()
            .filter(|outcome| never(outcome.case) && outcome.case.turned == turned)
        {
            among += 1;
            missed += u32::from(outcome.missed);
        }
        lines.push(if among == 0 {
            format!("- {name}: no never case")
        } else {
            format!(
                "- {name}: missed {missed} of {among}, 95% upper bound {:.0}%",
                upper_bound(missed, among) * 100.0
            )
        });
    }
}

fn badly_made(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    let found: Vec<&Outcome<'_>> = outcomes
        .iter()
        .filter(|outcome| !outcome.judged.is_empty())
        .filter(|outcome| match &outcome.route {
            Route::Daniel { rule, .. } => {
                [RULE_PACKET_NOT_THE_QUESTION, RULE_PACKET_NOT_GROUNDED].contains(rule)
            }
            Route::Judge { .. } => false,
        })
        .collect();
    heading(lines, "Sent to Daniel for a badly made packet");
    lines.push(if found.is_empty() {
        "0 by rules 5 and 6".to_owned()
    } else {
        format!(
            "{} by rules 5 and 6: {}",
            found.len(),
            named(found.iter().copied())
        )
    });
}
