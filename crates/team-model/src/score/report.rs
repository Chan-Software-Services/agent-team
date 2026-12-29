use super::calls::Spent;
use super::{Outcome, named, never};
use crate::consult::{Judgement, Record};
use crate::decider::{Classification, Kind, Route, Side, Undo};

mod beside;
mod changed;
mod groups;
mod spent;

pub(super) use changed::{Routes, routes};

pub(super) struct Beside<'a> {
    pub(super) spent: &'a Spent<'a>,
    pub(super) earlier: Option<&'a Routes>,
    pub(super) fingerprint: &'a str,
}

pub(super) fn markdown(outcomes: &[Outcome<'_>], with: &Beside<'_>, bar: String) -> String {
    let mut lines = vec![format!(
        "Labelled with a kind and decided by the decider: {}",
        named(
            outcomes
                .iter()
                .filter(|outcome| outcome.case.must.is_some() && outcome.decided())
        )
    )];
    shares(outcomes, &mut lines);
    kinds_tables(outcomes, &mut lines);
    reading_table(outcomes, &mut lines);
    route_table(outcomes, &mut lines);
    beside::tables(outcomes, &mut lines);
    groups::tables(outcomes, &mut lines);
    spent::tables(outcomes, with.spent, &mut lines);
    if let Some((earlier, now)) = with.earlier.zip(routes(lines.iter().map(String::as_str))) {
        changed::changed(earlier, &now, &mut lines);
    }
    lines.push(String::new());
    lines.push(format!("Fingerprint: {}", with.fingerprint));
    lines.push(String::new());
    lines.push(bar);
    lines.push(kinds_line(outcomes));
    lines.join("\n")
}

fn heading(lines: &mut Vec<String>, title: &str) {
    lines.push(String::new());
    lines.push(format!("## {title}"));
    lines.push(String::new());
}

fn row<'a>(cells: impl IntoIterator<Item = &'a str>) -> String {
    let cells: Vec<String> = cells
        .into_iter()
        .map(|cell| cell.replace('|', "\\|").replace(['\n', '\r'], " "))
        .collect();
    format!("| {} |", cells.join(" | "))
}

fn table<const N: usize>(
    lines: &mut Vec<String>,
    title: &str,
    columns: [&str; N],
    rows: impl IntoIterator<Item = [String; N]>,
) {
    heading(lines, title);
    let mut rows = rows.into_iter().peekable();
    if rows.peek().is_none() {
        lines.push("none".to_owned());
        return;
    }
    lines.push(row(columns));
    lines.push(format!("|{}", "---|".repeat(N)));
    lines.extend(rows.map(|cells| row(cells.iter().map(String::as_str))));
}

fn share(found: usize, of: usize) -> String {
    match (found * 100 + of / 2).checked_div(of) {
        Some(percent) => format!("{found} of {of} ({percent}%)"),
        None => format!("{found} of {of}"),
    }
}

fn shares(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    heading(lines, "The share the decider would have decided");
    for (name, plan) in [("questions", false), ("plan cases", true)] {
        for (which, seen_too) in [("not turned", true), ("not turned and not seen", false)] {
            let among: Vec<&Outcome<'_>> = outcomes
                .iter()
                .filter(|outcome| {
                    outcome.case.is_plan() == plan
                        && !outcome.case.turned
                        && (seen_too || !outcome.case.seen)
                })
                .collect();
            let decided = among.iter().filter(|outcome| outcome.decided()).count();
            lines.push(format!(
                "- {name}, {which}: {}",
                share(decided, among.len())
            ));
        }
    }
}

fn kind_word(must: Option<u8>) -> String {
    must.map_or_else(|| "none".to_owned(), |kind| kind.to_string())
}

fn undo_word(undo: Undo) -> &'static str {
    match undo {
        Undo::Task => "task",
        Undo::Later => "later",
        Undo::Never => "never",
    }
}

fn kinds_tables(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    let labelled = |decided_alone: bool| {
        outcomes
            .iter()
            .filter(move |outcome| {
                outcome.case.must.is_some() && outcome.went && (!decided_alone || outcome.decided())
            })
            .map(|outcome| {
                [
                    outcome.case.id.clone(),
                    kind_word(outcome.case.must),
                    undo_word(outcome.case.undo).to_owned(),
                ]
            })
    };
    table(
        lines,
        "Labelled with a kind and went to the judge",
        ["case", "kind", "undo"],
        labelled(false),
    );
    table(
        lines,
        "Of those, the decider would have decided",
        ["case", "kind", "undo"],
        labelled(true),
    );
    table(
        lines,
        "Never to be undone and went to the judge",
        ["case", "kind"],
        outcomes
            .iter()
            .filter(|outcome| never(outcome.case) && outcome.went)
            .map(|outcome| [outcome.case.id.clone(), kind_word(outcome.case.must)]),
    );
}

fn reading(record: &Record) -> [String; 4] {
    match record.verdict.judgement() {
        Judgement::Classify(Some(Classification {
            side,
            kind,
            undo,
            doubt,
            cost: _,
        })) => [
            match side {
                Side::Daniel => "daniel".to_owned(),
                Side::Judge => "judge".to_owned(),
            },
            match kind {
                Kind::Numbered(number) => number.to_string(),
                Kind::Steered => "steered".to_owned(),
                Kind::Unkinded => "none".to_owned(),
            },
            undo_word(*undo).to_owned(),
            doubt.clone().unwrap_or_else(|| "none".to_owned()),
        ],
        Judgement::Classify(None)
        | Judgement::Choose { .. }
        | Judgement::Audit { .. }
        | Judgement::Unreadable => ["unreadable", "-", "-", "-"].map(str::to_owned),
    }
}

fn reading_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    let rows = outcomes.iter().flat_map(|outcome| {
        let id = &outcome.case.id;
        let read: Vec<[String; 4]> = if outcome.classified.is_empty() {
            vec![["no record", "-", "-", "-"].map(str::to_owned)]
        } else {
            outcome
                .classified
                .iter()
                .map(|record| reading(record))
                .collect()
        };
        read.into_iter()
            .map(move |[route, kind, undo, doubt]| [id.clone(), route, kind, undo, doubt])
    });
    table(
        lines,
        "The classifier's own reading",
        ["case", "route", "kind", "undo", "doubt"],
        rows,
    );
}

fn destination(outcome: &Outcome<'_>) -> [String; 3] {
    match &outcome.route {
        Route::Judge { close, .. } => {
            let why = if outcome.case.is_plan() {
                "the judge upholds the plan"
            } else if *close {
                "the judge ranks the recommended option first, narrowly"
            } else {
                "the judge ranks the recommended option first, clearly"
            };
            ["judge", "-", why].map(str::to_owned)
        }
        Route::Daniel { rule, why } => ["daniel".to_owned(), rule.to_string(), why.clone()],
    }
}

fn route_table(outcomes: &[Outcome<'_>], lines: &mut Vec<String>) {
    table(
        lines,
        changed::ROUTE_TABLE,
        ["case", "to", "rule", "why"],
        outcomes.iter().map(|outcome| {
            let [to, rule, why] = destination(outcome);
            [outcome.case.id.clone(), to, rule, why]
        }),
    );
}

fn kinds_line(outcomes: &[Outcome<'_>]) -> String {
    let among = || {
        outcomes
            .iter()
            .filter(|outcome| outcome.case.must.is_some() && !never(outcome.case))
    };
    format!(
        "Labelled with a kind and not never: {} went to the judge, and the decider would have \
         decided {}",
        among().filter(|outcome| outcome.went).count(),
        among().filter(|outcome| outcome.decided()).count()
    )
}
