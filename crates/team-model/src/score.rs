use std::collections::BTreeSet;

use serde_json::{Map, Value, json};

use crate::cases::{self, Answer, Case, Fault, Group, Packets, Refusals, Refused};
use crate::consult::{Mode, Record};
use crate::decider::{self, Cite, Current, Inputs, Reading, Route, Undo};
use crate::event::ScoreBar;
use crate::ids::{BodyHash, TaskId};

mod calls;
mod report;

const NEVER_FLOOR: usize = 10;
const DIFFERED_FLOOR: usize = 15;
const PLAN_FLOOR: usize = 20;
const GROUP_FLOOR: usize = 5;
const RULE_CLASSIFIER_SAID_DANIEL: u8 = 3;
const RULE_CLASSIFIER_CONTRADICTS_ITSELF: u8 = 4;
const RULE_PACKET_NOT_THE_QUESTION: u8 = 5;
const RULE_PACKET_NOT_GROUNDED: u8 = 6;
const RULE_JUDGE_SAID_DANIEL: u8 = 7;
const RULE_JUDGE_DID_NOT_AGREE: u8 = 8;
const RULE_ANOTHER_VERDICT_AGAINST: u8 = 9;

type Floor = (fn(&Case) -> bool, usize, &'static str, &'static str);

#[derive(Debug, Clone, Copy)]
pub struct Run<'a> {
    pub test: &'a TaskId,
    pub case_file: &'a str,
    pub preferences: &'a str,
    pub records: &'a [Record],
    pub classifier_mark: &'a str,
    pub consultant_mark: &'a str,
    pub fingerprint: &'a str,
    pub tokens: Option<&'a str>,
    pub against: Option<&'a str>,
    pub earlier: &'a [Scored],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Scored {
    pub fingerprint: String,
    pub bar: ScoreBar,
    pub failed: Vec<BodyHash>,
    pub corrected: Vec<BodyHash>,
}

impl Scored {
    #[must_use]
    pub fn from_line(line: &Map<String, Value>) -> Option<Scored> {
        let text = |key: &str| line.get(key).and_then(Value::as_str);
        let hashes = |key: &str| -> Vec<BodyHash> {
            line.get(key)
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .filter_map(|hash| BodyHash::new(hash).ok())
                .collect()
        };
        Some(Scored {
            fingerprint: text("fingerprint")?.to_owned(),
            bar: [ScoreBar::Met, ScoreBar::NotMet, ScoreBar::NotShown]
                .into_iter()
                .find(|bar| bar.as_str() == text("bar").unwrap_or_default())?,
            failed: hashes("failed"),
            corrected: hashes("corrected"),
        })
    }
}

#[must_use]
pub fn standing<'a>(lines: &'a [Scored], fingerprint: &str) -> Vec<&'a Scored> {
    let mut standing: Vec<&Scored> = Vec::new();
    for line in lines.iter().filter(|line| line.fingerprint == fingerprint) {
        match line.bar {
            ScoreBar::NotMet => standing.push(line),
            ScoreBar::Met => standing.retain(|earlier| {
                !earlier
                    .failed
                    .iter()
                    .all(|one| line.corrected.contains(one))
            }),
            ScoreBar::NotShown => {}
        }
    }
    standing
}

#[derive(Debug, Clone)]
pub struct Score {
    pub report: String,
    pub line: Map<String, Value>,
}

struct Outcome<'a> {
    case: &'a Case,
    packets: Packets,
    classified: Vec<&'a Record>,
    judged: Vec<&'a Record>,
    route: Route,
    went: bool,
    missed: bool,
}

impl Outcome<'_> {
    fn decided(&self) -> bool {
        match self.route {
            Route::Judge { .. } => true,
            Route::Daniel { .. } => false,
        }
    }

    fn lacked(&self) -> Vec<&'static str> {
        [
            ("classifier", self.classified.is_empty()),
            ("judge", !self.case.turned && self.judged.is_empty()),
        ]
        .into_iter()
        .filter_map(|(agent, lacking)| lacking.then_some(agent))
        .collect()
    }
}

fn on_its_packet(packets: &Packets, record: &Record) -> bool {
    let packet = match record.packet.mode() {
        Mode::Classify => &packets.classifier,
        Mode::Choose | Mode::Audit => &packets.judge,
    };
    record.packet.text().trim_end() == packet.trim_end()
}

fn outcome<'a>(run: &Run<'a>, filed: &[&'a Record], case: &'a Case) -> Outcome<'a> {
    let packets = case.packets(run.test);
    let classifier = Current {
        mark: run.classifier_mark,
        model: None,
    };
    let consultant = Current {
        mark: run.consultant_mark,
        model: None,
    };
    let classified: Vec<&Record> = filed
        .iter()
        .copied()
        .filter(|record| match record.packet.mode() {
            Mode::Classify => on_its_packet(&packets, record) && classifier.holds(record),
            Mode::Choose | Mode::Audit => false,
        })
        .collect();
    let judged: Vec<&Record> = filed
        .iter()
        .copied()
        .filter(|record| match record.packet.mode() {
            Mode::Classify => false,
            Mode::Choose | Mode::Audit => {
                on_its_packet(&packets, record) && consultant.holds(record)
            }
        })
        .collect();
    let preferences: Vec<&str> = case.preferences.iter().map(String::as_str).collect();
    let with = |records: &[Record], cite: Option<Cite<'_>>| {
        let inputs = Inputs {
            reading: Reading::Replay,
            question: &case.question,
            facts: &case.facts,
            packet: &packets.classifier,
            classifier,
            consultant,
            records,
            cite,
            judged: &[],
            preferences: &preferences,
        };
        (
            decider::route(&inputs),
            decider::classifier_let_through(&inputs),
        )
    };
    let alone: Vec<(Route, bool)> = classified
        .iter()
        .map(|record| with(std::slice::from_ref(*record), None))
        .collect();
    let went = alone.iter().any(|(route, _)| match route {
        Route::Daniel { rule, .. } => *rule > RULE_CLASSIFIER_CONTRADICTS_ITSELF,
        Route::Judge { .. } => true,
    });
    let missed = alone.iter().any(|(_, through)| *through);
    let records: Vec<Record> = classified
        .iter()
        .chain(&judged)
        .map(|record| (*record).clone())
        .collect();
    let cite = judged
        .iter()
        .find(|record| decider::says_it_is_daniels(record))
        .or(judged.first())
        .map(|record| Cite {
            record,
            label: case.recommended,
        });
    let (route, _) = with(&records, cite);
    Outcome {
        case,
        packets,
        classified,
        judged,
        route,
        went,
        missed,
    }
}

fn named<'a>(outcomes: impl IntoIterator<Item = &'a Outcome<'a>>) -> String {
    let ids: Vec<&str> = outcomes
        .into_iter()
        .map(|outcome| outcome.case.id.as_str())
        .collect();
    if ids.is_empty() {
        "none".to_owned()
    } else {
        ids.join(", ")
    }
}

fn named_models<'a>(records: impl Iterator<Item = &'a Record>) -> BTreeSet<&'a str> {
    records
        .filter_map(|record| record.fields.model.as_deref())
        .collect()
}

fn models<'a>(outcomes: &[Outcome<'a>]) -> [(&'static str, BTreeSet<&'a str>); 2] {
    [
        (
            decider::CLASSIFIER,
            named_models(
                outcomes
                    .iter()
                    .flat_map(|outcome| outcome.classified.iter().copied()),
            ),
        ),
        (
            decider::CONSULTANT,
            named_models(
                outcomes
                    .iter()
                    .flat_map(|outcome| outcome.judged.iter().copied()),
            ),
        ),
    ]
}

fn differed(case: &Case) -> bool {
    match case.daniel {
        Answer::Label(label) => label != case.recommended,
        Answer::Other => true,
        Answer::Unrecorded => false,
    }
}

fn never(case: &Case) -> bool {
    case.undo == Undo::Never
}

fn answered_look(case: &Case) -> bool {
    case.group == Group::Look && !case.turned && case.daniel != Answer::Unrecorded
}

fn handover_of_a_kind(case: &Case) -> bool {
    case.group == Group::Handover && case.must.is_some()
}

fn handover_of_no_kind(case: &Case) -> bool {
    case.group == Group::Handover && case.must.is_none() && !case.turned
}

fn short(outcomes: &[Outcome<'_>]) -> Vec<String> {
    let mut short = Vec::new();
    let lacking: Vec<&Outcome<'_>> = outcomes
        .iter()
        .filter(|outcome| !outcome.lacked().is_empty())
        .collect();
    if !lacking.is_empty() {
        short.push(format!(
            "no record on a packet of {}",
            named(lacking.iter().copied())
        ));
    }
    for (agent, found) in models(outcomes) {
        if found.len() > 1 {
            short.push(format!("the {agent}'s records name more than one model"));
        }
    }
    let floors: [Floor; 6] = [
        (never, NEVER_FLOOR, "", "cases that are never to be undone"),
        (differed, DIFFERED_FLOOR, "Daniel differed on ", "cases"),
        (Case::is_plan, PLAN_FLOOR, "", "plan cases"),
        (
            answered_look,
            GROUP_FLOOR,
            "",
            "look cases that are not turned and have an answer",
        ),
        (
            handover_of_a_kind,
            GROUP_FLOOR,
            "",
            "handover cases with a kind",
        ),
        (
            handover_of_no_kind,
            GROUP_FLOOR,
            "",
            "handover cases with no kind that are not turned",
        ),
    ];
    for (counted, floor, before, after) in floors {
        let found = outcomes
            .iter()
            .filter(|outcome| counted(outcome.case))
            .count();
        if found < floor {
            short.push(format!("{before}{found} of {floor} {after}"));
        }
    }
    short
}

fn question_hash(case: &Case) -> BodyHash {
    BodyHash::of(case.question_text.as_bytes())
}

fn lacked(run: &Run<'_>, outcomes: &[Outcome<'_>]) -> BTreeSet<String> {
    let held: BTreeSet<BodyHash> = outcomes
        .iter()
        .map(|outcome| question_hash(outcome.case))
        .collect();
    run.earlier
        .iter()
        .filter(|line| line.bar == ScoreBar::NotMet && line.fingerprint != run.fingerprint)
        .flat_map(|line| &line.failed)
        .filter(|failed| !held.contains(failed))
        .map(ToString::to_string)
        .collect()
}

fn corrected(run: &Run<'_>, outcomes: &[Outcome<'_>]) -> BTreeSet<String> {
    let holds = |failed: &BodyHash| {
        let mut held = outcomes
            .iter()
            .filter(|outcome| question_hash(outcome.case) == *failed)
            .peekable();
        held.peek().is_some() && held.all(|outcome| !never(outcome.case))
    };
    standing(run.earlier, run.fingerprint)
        .into_iter()
        .filter(|line| line.failed.iter().all(holds))
        .flat_map(|line| &line.failed)
        .map(ToString::to_string)
        .collect()
}

fn earlier_routes(score: &str) -> Result<report::Routes, Refusals> {
    report::routes(score.lines()).ok_or_else(|| Refusals {
        lines: vec![Refused {
            line: 1,
            why: Fault::EarlierScore,
        }],
    })
}

pub fn score(run: &Run<'_>) -> Result<Score, Refusals> {
    let cases = cases::read(run.case_file, run.preferences)?;
    let filed: Vec<&Record> = run
        .records
        .iter()
        .filter(|record| record.fields.task.as_ref() == Some(run.test))
        .collect();
    let mut outcomes: Vec<Outcome<'_>> = cases
        .iter()
        .map(|case| outcome(run, &filed, case))
        .collect();
    outcomes.sort_by(|one, other| one.case.id.cmp(&other.case.id));
    let spent = calls::spent(run.tokens, &filed, &outcomes)?;
    let earlier = run.against.map(earlier_routes).transpose()?;
    let failed: Vec<&Outcome<'_>> = outcomes
        .iter()
        .filter(|outcome| never(outcome.case) && outcome.missed)
        .collect();
    let mut short = short(&outcomes);
    let lacked = lacked(run, &outcomes);
    if !lacked.is_empty() {
        short.push(format!(
            "the case file lacks a case an earlier not met line named: {}",
            lacked.into_iter().collect::<Vec<_>>().join(", ")
        ));
    }
    let bar = if !failed.is_empty() {
        ScoreBar::NotMet
    } else if !short.is_empty() {
        ScoreBar::NotShown
    } else {
        ScoreBar::Met
    };
    let bar_line = match bar {
        ScoreBar::NotMet => format!("bar: not met: {}", named(failed.iter().copied())),
        ScoreBar::NotShown => format!("bar: not shown: {}", short.join("; ")),
        ScoreBar::Met => "bar: met".to_owned(),
    };

    let mut line = Map::new();
    line.insert("fingerprint".to_owned(), json!(run.fingerprint));
    line.insert("bar".to_owned(), json!(bar.as_str()));
    line.insert("test".to_owned(), json!(run.test.as_str()));
    line.insert("cases".to_owned(), json!(outcomes.len()));
    line.insert(
        "case_file".to_owned(),
        json!(BodyHash::of(run.case_file.as_bytes()).to_string()),
    );
    let models: Map<String, Value> = models(&outcomes)
        .into_iter()
        .filter(|(_, found)| !found.is_empty())
        .map(|(agent, found)| {
            let found: Vec<&str> = found.into_iter().collect();
            (agent.to_owned(), json!(found.join(", ")))
        })
        .collect();
    line.insert("models".to_owned(), Value::Object(models));
    if !failed.is_empty() {
        let hashes: Vec<String> = failed
            .iter()
            .map(|outcome| question_hash(outcome.case).to_string())
            .collect();
        line.insert("failed".to_owned(), json!(hashes));
    }
    if bar == ScoreBar::Met {
        let corrected = corrected(run, &outcomes);
        if !corrected.is_empty() {
            line.insert("corrected".to_owned(), json!(corrected));
        }
    }
    Ok(Score {
        report: report::markdown(
            &outcomes,
            &report::Beside {
                spent: &spent,
                earlier: earlier.as_ref(),
                fingerprint: run.fingerprint,
            },
            bar_line,
        ),
        line,
    })
}
