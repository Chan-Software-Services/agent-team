use std::collections::BTreeMap;

use super::super::Outcome;
use super::super::calls::{Call, Spent};
use super::{heading, table};
use crate::cases::{Answer, day};

const SECONDS_IN_A_TENTH_OF_AN_HOUR: i64 = 360;

fn hours(seconds: i64) -> String {
    let tenths = (seconds + SECONDS_IN_A_TENTH_OF_AN_HOUR / 2) / SECONDS_IN_A_TENTH_OF_AN_HOUR;
    format!("{}.{}", tenths / 10, tenths % 10)
}

fn waited(outcome: &Outcome<'_>) -> Option<(String, i64)> {
    let case = outcome.case;
    if !outcome.decided() || case.turned || case.daniel == Answer::Unrecorded {
        return None;
    }
    let answered = case.answered?;
    Some((
        day(&case.asked.to_string()).to_owned(),
        answered.as_second() - case.asked.as_second(),
    ))
}

fn hours_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    let mut days: BTreeMap<String, i64> = BTreeMap::new();
    for (day, seconds) in outcomes.iter().filter_map(waited) {
        *days.entry(day).or_default() += seconds;
    }
    let all: i64 = days.values().sum();
    let total = (!days.is_empty()).then(|| ["in all".to_owned(), hours(all)]);
    table(
        lines,
        "Hours the decided cases waited",
        ["day asked", "hours"],
        days.into_iter()
            .map(|(day, seconds)| [day, hours(seconds)])
            .chain(total),
    );
}

#[derive(Default, Clone, Copy)]
struct Sum {
    calls: usize,
    tokens: Option<u64>,
}

impl Sum {
    fn add(&mut self, call: &Call<'_>) {
        self.calls += 1;
        if let Some(tokens) = call.tokens {
            self.tokens = Some(self.tokens.unwrap_or(0).saturating_add(tokens));
        }
    }

    fn row(self, name: String) -> [String; 3] {
        let tokens = self
            .tokens
            .map_or_else(|| "-".to_owned(), |tokens| tokens.to_string());
        [name, self.calls.to_string(), tokens]
    }
}

fn sums<K: Ord>(
    lines: &mut Vec<String>,
    title: &str,
    column: &str,
    calls: &[Call<'_>],
    key: impl Fn(&Call<'_>) -> K,
    name: impl Fn(K) -> String,
) {
    let mut groups: BTreeMap<K, Sum> = BTreeMap::new();
    let mut all = Sum::default();
    for call in calls {
        groups.entry(key(call)).or_default().add(call);
        all.add(call);
    }
    let total = (!calls.is_empty()).then(|| all.row("in all".to_owned()));
    table(
        lines,
        title,
        [column, "calls", "tokens"],
        groups
            .into_iter()
            .map(|(key, sum)| sum.row(name(key)))
            .chain(total),
    );
}

fn token_counts(spent: &Spent<'_>, lines: &mut Vec<String>) {
    heading(lines, "Token counts");
    let Some(unknown) = &spent.unknown else {
        lines.push("- no token count given".to_owned());
        return;
    };
    let lacking = spent
        .calls
        .iter()
        .filter(|call| call.tokens.is_none())
        .count();
    if lacking == 0 && unknown.is_empty() {
        lines.push("- a token count for each call".to_owned());
    }
    if lacking > 0 {
        lines.push(format!("- calls with no token count: {lacking}"));
    }
    if !unknown.is_empty() {
        let refs: Vec<&str> = unknown.iter().map(String::as_str).collect();
        lines.push(format!(
            "- refs of no record of the test's task: {}",
            refs.join(", ")
        ));
    }
}

fn lacking(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Cases lacking a record",
        ["case", "lacks"],
        outcomes.iter().filter_map(|outcome| {
            let lacked = outcome.lacked();
            (!lacked.is_empty()).then(|| [outcome.case.id.clone(), lacked.join(", ")])
        }),
    );
}

fn repeats(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        "Cases with more than one classifier record",
        ["case", "records"],
        outcomes
            .iter()
            .filter(|outcome| outcome.classified.len() > 1)
            .map(|outcome| {
                let refs: Vec<String> = outcome
                    .classified
                    .iter()
                    .map(|record| record.reference())
                    .collect();
                [outcome.case.id.clone(), refs.join(", ")]
            }),
    );
}

fn strays(spent: &Spent<'_>, lines: &mut Vec<String>) {
    let mut rows: Vec<[String; 3]> = spent
        .calls
        .iter()
        .filter(|call| call.case.is_none())
        .map(|call| {
            [
                call.record.reference(),
                call.record.packet.mode().to_string(),
                call.record.fields.recorded.as_str().to_owned(),
            ]
        })
        .collect();
    rows.sort();
    table(
        lines,
        "Records matching no case",
        ["record", "mode", "recorded"],
        rows,
    );
}

pub(super) fn tables(outcomes: &[Outcome<'_>], spent: &Spent<'_>, lines: &mut Vec<String>) {
    hours_table(outcomes, lines);
    sums(
        lines,
        "Calls and tokens by question",
        "question",
        &spent.calls,
        |call| {
            (
                call.case.is_none(),
                call.case.unwrap_or("no case").to_owned(),
            )
        },
        |(_, name)| name,
    );
    sums(
        lines,
        "Calls and tokens by day",
        "day recorded",
        &spent.calls,
        |call| day(call.record.fields.recorded.as_str()).to_owned(),
        |day| day,
    );
    token_counts(spent, lines);
    lacking(outcomes, lines);
    repeats(outcomes, lines);
    strays(spent, lines);
}
