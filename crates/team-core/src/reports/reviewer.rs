use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Map, Value, json};
use team_model::contract::{CONTRACT, FieldType};
use team_model::event::Review;
use team_model::report::{Confirmed, Done, Gate, ReviewVerdict, ReviewWord};
use team_model::role::Role;
use team_model::session::TaskSession;

use super::simple::{Check, Events, one, text_value};
use super::{Fields, Sender, event_value, is_sha, pr_url, wrong_sender};

const SERIOUS: [&str; 4] = ["blocking", "correctness", "security", "real-data"];
const FINDING_KINDS: [&str; 6] = [
    "blocking",
    "correctness",
    "security",
    "real-data",
    "note-change",
    "note-before",
];
const GUARDED: [&str; 6] = [
    "ci",
    "migrations",
    "deploy",
    "permissions",
    "secrets",
    "guardrails",
];
const ON_CHANGE: &str = "lines the PR changes";
const ON_BEFORE: &str = "code the PR did not change";
const SET_BY_TEAMD: [&str; 6] = [
    "ts",
    "task",
    "event",
    "report_id",
    "report_kind",
    "report_session",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Facts {
    pub reviewers: Vec<TaskSession>,
    pub heads: BTreeMap<String, String>,
    pub outside_scope: BTreeMap<String, Vec<String>>,
    pub apps: Vec<String>,
    pub pr_project: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Reviewed {
    pub events: Vec<Value>,
}

#[must_use]
pub fn sends_back(pending: &[Value]) -> bool {
    pending
        .iter()
        .filter(|event| event.get("event").is_some_and(|kind| kind == Review::KIND))
        .any(|review| {
            SERIOUS.iter().any(|kind| {
                review
                    .get("findings")
                    .and_then(|findings| findings.get(*kind))
                    .and_then(Value::as_u64)
                    .is_some_and(|count| count > 0)
            })
        })
}

pub fn verdict(
    sender: &TaskSession,
    facts: &Facts,
    report: &ReviewVerdict,
) -> Result<Reviewed, Vec<String>> {
    let word = match report.verdict {
        ReviewWord::Pass => "pass",
        ReviewWord::Findings => "findings",
    };
    let target = report.target.trim();
    app_sender(sender, facts).map_err(|problem| vec![problem])?;
    if report.verdict == ReviewWord::Pass && !is_sha(target) && pr_url(target).is_none() {
        return Err(vec![format!(
            "the verdict report's pass takes a PR url or a head of 7 to 40 hex digits, got '{target}'"
        )]);
    }
    if let Some(problem) = wrong_sender("verdict", sender) {
        return Err(vec![problem]);
    }
    if let Some(project) = &sender.project
        && !facts.pr_project.is_empty()
        && *project != facts.pr_project
    {
        return Err(vec![format!(
            "the verdict names {target}, a PR of {}, but {} was launched in {project}",
            facts.pr_project,
            launch_name(sender)
        )]);
    }
    let recorded = sender
        .brief
        .as_ref()
        .and_then(|brief| facts.heads.get(brief));
    let head = match recorded {
        Some(head) => head.clone(),
        None if report.verdict == ReviewWord::Pass && is_sha(target) => target.to_owned(),
        None => return Err(vec![unknown_head(sender, report.verdict, target)]),
    };
    let outside_scope = sender
        .brief
        .as_ref()
        .and_then(|brief| facts.outside_scope.get(brief))
        .map_or(&[][..], Vec::as_slice);
    let memory = review_problems(sender, word, report, outside_scope)?;
    let task = &sender.task;
    let mut fields: Fields = vec![
        ("verdict".to_owned(), text_value(word)),
        ("head".to_owned(), Value::from(head)),
        (
            "findings".to_owned(),
            Value::Object(
                report
                    .findings
                    .iter()
                    .map(|(kind, count)| (kind.clone(), Value::from(*count)))
                    .collect(),
            ),
        ),
    ];
    let lists = [
        ("change", &report.change),
        ("before", &report.before),
        ("design", &report.design),
        ("user", &report.user),
    ];
    fields.extend(
        lists
            .into_iter()
            .filter(|(_, list)| !list.is_empty())
            .map(|(name, list)| (name.to_owned(), Value::from(list.clone()))),
    );
    fields.push(("guarded".to_owned(), Value::from(report.guarded.clone())));
    if !report.widening.is_empty() {
        fields.push(("widening".to_owned(), Value::from(report.widening.clone())));
    }
    if !report.checks.is_empty() {
        fields.push(("checks".to_owned(), Value::from(report.checks.clone())));
    }
    if !report.confirmed.is_empty() {
        let confirmed: Vec<Value> = report
            .confirmed
            .iter()
            .map(|one| json!({"path": one.path, "reason": one.reason.trim()}))
            .collect();
        fields.push(("confirmed".to_owned(), Value::from(confirmed)));
    }
    fields.extend(memory.map(|memory| ("memory".to_owned(), Value::from(memory))));
    let done = vec![
        ("role".to_owned(), text_value("reviewer")),
        ("session".to_owned(), Value::from(sender.session.clone())),
        (
            "review".to_owned(),
            Value::Object(fields.iter().cloned().collect()),
        ),
        ("target".to_owned(), Value::from(report.target.clone())),
    ];
    Ok(Reviewed {
        events: vec![event_value(task, "done", done)],
    })
}

pub fn gate(gate: &Gate) -> Events {
    if gate.pairs.is_empty() {
        return Err(vec![
            "the gate report takes key=value pairs, and gives none".to_owned(),
        ]);
    }
    let kind = CONTRACT.kind("gate-run");
    let types: BTreeMap<&str, FieldType> = kind
        .map(|kind| kind.field_types().into_iter().collect())
        .unwrap_or_default();
    let mut problems = Vec::new();
    let mut fields: Fields = Vec::new();
    for (key, raw) in &gate.pairs {
        let raw = raw.trim();
        let want = types.get(key.as_str()).copied();
        if !pair_key(key) {
            problems.push(format!(
                "the gate report's {key} is not a key: a key is a lowercase letter, then lowercase letters, digits and _"
            ));
        } else if SET_BY_TEAMD.contains(&key.as_str()) {
            problems.push(format!("the gate report's {key} is set by teamd"));
        } else if raw.is_empty() {
            problems.push(format!("the gate report's {key}= is empty"));
        } else if let Some(FieldType::OneOf(words)) = want
            && !words.contains(&raw)
        {
            problems.push(format!(
                "the gate report's {key} is one of {}, got '{raw}'",
                listed(
                    &words
                        .iter()
                        .map(|word| (*word).to_owned())
                        .collect::<Vec<_>>()
                )
            ));
        } else {
            match typed_value(key, raw, want) {
                Ok(value) => fields.push((key.clone(), value)),
                Err(found) => problems.extend(
                    found
                        .into_iter()
                        .map(|problem| format!("the gate report's {problem}")),
                ),
            }
        }
    }
    let required = kind.map_or(&[][..], |kind| kind.required);
    problems.extend(
        required
            .iter()
            .filter(|(name, _)| !gate.pairs.contains_key(*name))
            .map(|(name, _)| format!("the gate report gives no {name}, which a gate-run needs")),
    );
    if problems.is_empty() {
        let mut line = Map::new();
        line.insert("event".to_owned(), Value::from("gate-run"));
        line.extend(fields.iter().cloned());
        problems.extend(
            CONTRACT
                .kind_problems(&Value::Object(line), false)
                .into_iter()
                .map(|problem| format!("the gate report's {problem}")),
        );
    }
    if !problems.is_empty() {
        return Err(problems);
    }
    Ok(vec![("gate-run", fields)])
}

pub fn done(sender: &Sender, done: &Done) -> Events {
    let mut check = Check::new("done");
    if sender.role == Role::Ops {
        let report = check.filled("report", &done.report);
        check.done()?;
        return one(
            "done",
            [
                ("role", text_value("ops")),
                ("session", text_value(&sender.session)),
                ("report_chars", Value::from(report.chars().count())),
            ],
        );
    }
    let report = check.line("report", &done.report);
    check.done()?;
    one(
        "done",
        [
            ("role", text_value(sender.role.word())),
            ("session", text_value(&sender.session)),
            ("report", text_value(report)),
        ],
    )
}

fn pair_key(key: &str) -> bool {
    let mut letters = key.bytes();
    letters
        .next()
        .is_some_and(|first| first.is_ascii_lowercase())
        && letters
            .all(|letter| letter.is_ascii_lowercase() || letter.is_ascii_digit() || letter == b'_')
}

fn launch_name(launch: &TaskSession) -> String {
    format!("{} ({})", launch.name(), launch.session)
}

fn app_sender(sender: &TaskSession, facts: &Facts) -> Result<(), String> {
    let all = &facts.reviewers;
    let project = if facts.pr_project.is_empty() {
        all.iter()
            .rev()
            .find(|launch| launch.session == sender.session)
            .or_else(|| all.last())
            .and_then(|launch| launch.project.clone())
            .unwrap_or_default()
    } else {
        facts.pr_project.clone()
    };
    let app = if project.is_empty() {
        facts.apps.first().cloned().unwrap_or_default()
    } else if facts.apps.contains(&project) {
        project.clone()
    } else {
        String::new()
    };
    let latest = all.iter().rev().find(|launch| {
        project.is_empty() || launch.project.as_ref().is_none_or(|own| *own == project)
    });
    let projects: BTreeSet<&String> = all
        .iter()
        .filter_map(|launch| launch.project.as_ref())
        .collect();
    let place = if projects.len() > 1 {
        format!(" in {project}")
    } else {
        String::new()
    };
    let task = &sender.task;
    match latest {
        _ if app.is_empty() || all.is_empty() => Ok(()),
        Some(latest) if latest.session == sender.session => Ok(()),
        None => Err(format!(
            "the reviewer App posts agent-review on {app}, so its verdict is taken only from a reviewer session in {project}, and {task} has launched none there"
        )),
        Some(latest) => Err(format!(
            "the report's session {} is not {task}'s latest reviewer session{place}, {}: the reviewer App posts agent-review on {app}, so its verdict is taken only from that session",
            sender.session,
            launch_name(latest)
        )),
    }
}

fn unknown_head(sender: &TaskSession, word: ReviewWord, target: &str) -> String {
    let read = match &sender.brief {
        Some(brief) => format!("read {brief}, which has no record with a head"),
        None => "read no brief".to_owned(),
    };
    let names = match word {
        ReviewWord::Pass => format!("names {target}, not a head"),
        ReviewWord::Findings => "names no head".to_owned(),
    };
    format!(
        "the review's head is not known: the reviewer's latest launch ({}) {read}, and the verdict {names}; log the review by hand with head=<the full sha reviewed>",
        sender.session
    )
}

fn review_problems(
    sender: &TaskSession,
    word: &str,
    report: &ReviewVerdict,
    outside_scope: &[String],
) -> Result<Option<String>, Vec<String>> {
    let findings = &report.findings;
    let mut problems = Vec::new();
    let mut kind_lines: Vec<String> = FINDING_KINDS
        .iter()
        .filter(|kind| !findings.contains_key(**kind))
        .map(|kind| format!("{kind}: missing"))
        .collect();
    kind_lines.extend(
        findings
            .keys()
            .filter(|key| !FINDING_KINDS.contains(&key.as_str()))
            .map(|key| format!("{key}: not a finding kind")),
    );
    let findings_ok = kind_lines.is_empty();
    if !findings_ok {
        problems.push(format!(
            "findings holds the count of each finding kind, exactly {}, each a whole number:{}",
            listed(&FINDING_KINDS.map(str::to_owned)),
            lines(&kind_lines)
        ));
    }
    let count = |kind: &str| findings.get(kind).copied().unwrap_or(0);
    let before_ok = number_problems(&report.before).is_empty();
    let notes = |name: &str, list: &[u32], kind: &str, place: &str, problems: &mut Vec<String>| {
        let shape = number_problems(list);
        if !shape.is_empty() {
            problems.push(format!(
                "{name} lists the numbers of the plain notes on {place}, each a whole number above 0, once:{}",
                lines(&shape)
            ));
        }
        if !findings_ok {
            return;
        }
        let counted = count(kind);
        let counted_notes = format!("{} on {place}", plural(counted as usize, "plain note"));
        if list.is_empty() && counted > 0 {
            problems.push(format!(
                "findings counts {counted_notes}: {name} lists their numbers"
            ));
        } else if !list.is_empty() && shape.is_empty() && list.len() != counted as usize {
            problems.push(format!(
                "{name} lists {}, but findings counts {counted_notes}",
                plural(list.len(), "note")
            ));
        }
    };
    let also_before = |name: &str, list: &[u32], problems: &mut Vec<String>| {
        if !before_ok {
            return;
        }
        let named: BTreeSet<u32> = list
            .iter()
            .copied()
            .filter(|number| report.before.contains(number))
            .collect();
        if !named.is_empty() {
            problems.push(format!(
                "{name} names {} {}, which before lists as on code the PR did not change",
                if named.len() == 1 { "note" } else { "notes" },
                numbered(&named)
            ));
        }
    };
    notes(
        "change",
        &report.change,
        "note-change",
        ON_CHANGE,
        &mut problems,
    );
    also_before("change", &report.change, &mut problems);
    notes(
        "before",
        &report.before,
        "note-before",
        ON_BEFORE,
        &mut problems,
    );
    if findings_ok && word == "findings" && SERIOUS.iter().all(|kind| count(kind) == 0) {
        problems.push(format!(
            "{}'s review counts no blocking, correctness, security or real-data finding, so it is a pass: report verdict pass (and, where you set agent-review yourself, success)",
            sender.task
        ));
    }
    for (name, list, which) in [
        ("design", &report.design, "that name a design smell"),
        (
            "user",
            &report.user,
            "about a fault a user of the product would hit",
        ),
    ] {
        marked_problems(name, list, which, report, &mut problems);
    }
    let both: BTreeSet<u32> = report
        .user
        .iter()
        .copied()
        .filter(|number| report.design.contains(number))
        .collect();
    if !both.is_empty() {
        problems.push(format!(
            "user names {} {}, which design lists: a note is a design note or a user note, never both",
            if both.len() == 1 { "note" } else { "notes" },
            numbered(&both)
        ));
    }
    let widening = number_problems(&report.widening);
    if !widening.is_empty() {
        problems.push(format!(
            "widening lists the numbers of the findings in what the last fix added, each a whole number above 0, once:{}",
            lines(&widening)
        ));
    }
    also_before("widening", &report.widening, &mut problems);
    let guarded: Vec<String> = report
        .guarded
        .iter()
        .filter(|area| !GUARDED.contains(&area.as_str()))
        .map(|area| format!("{}: not a guarded area", Value::from(area.as_str())))
        .collect();
    if !guarded.is_empty() {
        problems.push(format!(
            "guarded lists the guarded areas the change touches, each one of {}:{}",
            listed(&GUARDED.map(str::to_owned)),
            lines(&guarded)
        ));
    }
    if !report.checks.is_empty() && (word == "findings" || !distinct_commands(&report.checks)) {
        problems.push("the verdict's checks lists only the commands of check boxes a pass read, each once, on one line and with no backtick".to_owned());
    }
    let confirmed = confirmed_problems(&report.confirmed, outside_scope);
    if !confirmed.is_empty() {
        problems.push(format!(
            "confirmed lists the paths of the brief's Files outside the approved scope that the change needs, each once as {{path, reason}} with a reason of one line:{}",
            lines(&confirmed)
        ));
    }
    let mut check = Check::new("verdict");
    let memory = report
        .memory
        .as_deref()
        .map(|memory| check.line("memory", memory).to_owned());
    if let Err(found) = check.done() {
        problems.extend(found);
    }
    if problems.is_empty() {
        Ok(memory)
    } else {
        Err(problems)
    }
}

fn confirmed_problems(confirmed: &[Confirmed], outside_scope: &[String]) -> Vec<String> {
    let listed: BTreeSet<&String> = outside_scope.iter().collect();
    let mut seen = BTreeMap::new();
    for one in confirmed {
        *seen.entry(&one.path).or_insert(0) += 1;
    }
    let shown = |path: &String| Value::from(path.as_str());
    let mut problems: Vec<String> = seen
        .keys()
        .filter(|path| !listed.contains(*path))
        .map(|path| format!("{}: not in the brief's list", shown(path)))
        .collect();
    problems.extend(
        confirmed
            .iter()
            .filter(|one| {
                let reason = one.reason.trim();
                reason.is_empty() || reason.contains(['\n', '\r'])
            })
            .map(|one| format!("{}: its reason is not one line of text", shown(&one.path))),
    );
    problems.extend(
        seen.into_iter()
            .filter(|(_, times)| *times > 1)
            .map(|(path, times)| format!("{}: named {times} times", shown(path))),
    );
    problems
}

fn distinct_commands(checks: &[String]) -> bool {
    let mut seen = BTreeSet::new();
    checks.iter().all(|command| {
        !command.is_empty() && !command.contains(['\n', '\r', '`']) && seen.insert(command)
    })
}

fn marked_problems(
    name: &str,
    list: &[u32],
    which: &str,
    report: &ReviewVerdict,
    problems: &mut Vec<String>,
) {
    let numbers = number_problems(list);
    if !numbers.is_empty() {
        problems.push(format!(
            "{name} lists the numbers of the plain notes {which}, each a whole number above 0, once:{}",
            lines(&numbers)
        ));
        return;
    }
    let unlisted: BTreeSet<u32> = list
        .iter()
        .copied()
        .filter(|number| !report.change.contains(number) && !report.before.contains(number))
        .collect();
    if !unlisted.is_empty() {
        problems.push(format!(
            "{name} names {} {}, which neither change nor before lists: a {name} note is a plain note of one scope",
            if unlisted.len() == 1 { "note" } else { "notes" },
            numbered(&unlisted)
        ));
    }
}

fn number_problems(list: &[u32]) -> Vec<String> {
    let mut problems: Vec<String> = list
        .iter()
        .filter(|number| **number < 1)
        .map(|number| format!("{number}: not a finding number"))
        .collect();
    let mut seen = BTreeMap::new();
    for number in list {
        *seen.entry(*number).or_insert(0) += 1;
    }
    problems.extend(
        seen.into_iter()
            .filter(|(_, times)| *times > 1)
            .map(|(number, _)| format!("{number}: listed twice")),
    );
    problems
}

fn lines(items: &[String]) -> String {
    items.iter().map(|item| format!("\n  {item}")).collect()
}

fn listed(items: &[String]) -> String {
    match items.split_last() {
        Some((last, rest)) if !rest.is_empty() => format!("{} and {last}", rest.join(", ")),
        Some((last, _)) => last.clone(),
        None => String::new(),
    }
}

fn numbered(numbers: &BTreeSet<u32>) -> String {
    listed(&numbers.iter().map(u32::to_string).collect::<Vec<_>>())
}

fn plural(count: usize, noun: &str) -> String {
    if count == 1 {
        format!("{count} {noun}")
    } else {
        format!("{count} {noun}s")
    }
}

fn typed_value(name: &str, raw: &str, want: Option<FieldType>) -> Result<Value, Vec<String>> {
    let listish = matches!(
        want,
        Some(FieldType::Array | FieldType::Numbers | FieldType::Object)
    );
    let value = if listish && raw.trim_start().starts_with(['[', '{']) {
        serde_json::from_str(raw)
            .map_err(|_| vec![format!("{name} starts as JSON, but is not JSON: {raw}")])?
    } else if matches!(want, Some(FieldType::Array | FieldType::Numbers)) {
        if raw.trim() == "none" {
            Value::Array(Vec::new())
        } else {
            Value::from(items(name, raw)?)
        }
    } else if want == Some(FieldType::Object) {
        key_values(name, &items(name, raw)?)?
    } else if matches!(
        want,
        Some(FieldType::OneOf(_) | FieldType::String | FieldType::Id | FieldType::Digits)
    ) || matches!(name, "message" | "channel" | "conversation")
        || long_whole(raw)
    {
        Value::from(raw)
    } else {
        serde_json::from_str::<Value>(raw)
            .ok()
            .filter(|value| !value.is_null())
            .unwrap_or_else(|| Value::from(raw))
    };
    match (want, value) {
        (Some(FieldType::Numbers), Value::Array(list)) => whole_numbers(name, list),
        (_, value) => Ok(value),
    }
}

fn items(name: &str, raw: &str) -> Result<Vec<String>, Vec<String>> {
    let items: Vec<String> = raw.split(',').map(|item| item.trim().to_owned()).collect();
    if items.iter().any(String::is_empty) {
        Err(vec![format!("{name} has an empty item in '{raw}'")])
    } else {
        Ok(items)
    }
}

fn key_values(name: &str, pairs: &[String]) -> Result<Value, Vec<String>> {
    let mut problems = Vec::new();
    let mut object = Map::new();
    let mut twice = BTreeSet::new();
    for pair in pairs {
        let Some((key, value)) = key_value(pair) else {
            problems.push(format!("{name}: {pair} is not a key:value pair"));
            continue;
        };
        if object
            .insert(key.to_owned(), number_or_text(value))
            .is_some()
        {
            twice.insert(key.to_owned());
        }
    }
    problems.extend(
        twice
            .into_iter()
            .map(|key| format!("{name}: {key} is given twice")),
    );
    if problems.is_empty() {
        Ok(Value::Object(object))
    } else {
        Err(problems)
    }
}

fn key_value(pair: &str) -> Option<(&str, &str)> {
    let (key, value) = pair.split_once(':')?;
    let (key, value) = (key.trim_end(), value.trim_start());
    (!key.is_empty() && !value.is_empty() && !value.contains('\n')).then_some((key, value))
}

fn number_or_text(value: &str) -> Value {
    let digits = value.strip_prefix('-').unwrap_or(value);
    let (whole, fraction) = digits.split_once('.').unwrap_or((digits, ""));
    let numeric = !whole.is_empty()
        && whole.bytes().all(|byte| byte.is_ascii_digit())
        && (fraction.is_empty() == !digits.contains('.'))
        && fraction.bytes().all(|byte| byte.is_ascii_digit());
    if !numeric {
        return Value::from(value);
    }
    value
        .parse::<i64>()
        .map(Value::from)
        .or_else(|_| value.parse::<f64>().map(Value::from))
        .unwrap_or_else(|_| Value::from(value))
}

fn long_whole(raw: &str) -> bool {
    let digits = raw.strip_prefix('-').unwrap_or(raw);
    digits.len() >= 16 && digits.bytes().all(|byte| byte.is_ascii_digit())
}

fn whole_numbers(name: &str, list: Vec<Value>) -> Result<Value, Vec<String>> {
    let list: Vec<Value> = list
        .into_iter()
        .map(|item| match item.as_str() {
            Some(text)
                if (1..=15).contains(&text.len())
                    && text.bytes().all(|byte| byte.is_ascii_digit()) =>
            {
                text.parse::<u64>().map_or(item.clone(), Value::from)
            }
            _ => item,
        })
        .collect();
    let bad: Vec<String> = list
        .iter()
        .filter(|item| !team_model::contract::whole_number(item))
        .map(|item| {
            let shown = item
                .as_str()
                .map_or_else(|| item.to_string(), str::to_owned);
            format!("{name}: {shown} is not a whole number")
        })
        .collect();
    if bad.is_empty() {
        Ok(Value::Array(list))
    } else {
        Err(bad)
    }
}
