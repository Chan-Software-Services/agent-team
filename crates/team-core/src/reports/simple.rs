use serde_json::Value;
use team_model::report::{AllowedWay, Blocked, Failed, Injection, NeedToolkit, Paused, Question};
use team_model::role::Role;

use super::{Fields, Sender};

const STOW: &str = "stow";

pub(super) type Events = Result<Vec<(&'static str, Fields)>, Vec<String>>;

pub fn question(sender: &Sender, question: &Question) -> Events {
    let mut check = Check::new("question");
    if sender.role == Role::Ops {
        let text = check.filled("text", &question.text);
        check.done()?;
        return one(
            "question",
            [
                ("role", text_value("ops")),
                ("chars", Value::from(text.chars().count())),
            ],
        );
    }
    let text = check.line("text", &question.text);
    check.done()?;
    one(
        "question",
        [
            ("role", text_value(sender.role.word())),
            ("text", text_value(text)),
        ],
    )
}

pub fn blocked(sender: &Sender, blocked: &Blocked) -> Events {
    let mut check = Check::new("blocked");
    let what = check.line("what", &blocked.what);
    let why = check.line("why", &blocked.why);
    check.done()?;
    park(sender, "blocked", &format!("{what} {why}"), "worker")
}

pub fn allowed_way(sender: &Sender, allowed: &AllowedWay) -> Events {
    let mut check = Check::new("allowed-way");
    let what = check.word("what", &allowed.what, "the refused tool or command");
    let why = check.line("why", &allowed.why);
    let way = allowed
        .way
        .as_deref()
        .map(str::trim)
        .filter(|way| !way.is_empty());
    let way = way.map(|way| check.line("way", way));
    check.done()?;
    let mut fields = vec![
        ("role", text_value(sender.role.word())),
        ("what", text_value(what)),
        ("why", text_value(why)),
        ("session", text_value(&sender.session)),
    ];
    fields.extend(way.map(|way| ("way", text_value(way))));
    one("denied", fields)
}

pub fn need_toolkit(sender: &Sender, need: &NeedToolkit) -> Events {
    let mut check = Check::new("need-toolkit");
    let name = check.word("name", &need.name, "the toolkit's");
    check.done()?;
    park(
        sender,
        "blocked",
        &format!("needs toolkit {name}"),
        "worker",
    )
}

pub fn paused(sender: &Sender, paused: &Paused) -> Events {
    let mut check = Check::new("paused");
    let why = check.line("why", &paused.why);
    let cause = paused_cause(why);
    if paused.work_left.is_some() && cause != STOW {
        check.refuse("the paused report's work_left is taken only with a why of stowed".to_owned());
    }
    check.done()?;
    let mut fields = park_fields(sender, why, cause);
    fields.extend(
        paused
            .work_left
            .map(|left| ("work_left", Value::from(left))),
    );
    one("paused", fields)
}

pub fn failed(failed: &Failed) -> Events {
    let mut check = Check::new("failed");
    let why = check.line("why", &failed.why);
    check.done()?;
    one("failed", [("reason", text_value(why))])
}

pub fn injection(sender: &Sender, injection: &Injection) -> Events {
    let mut check = Check::new("injection");
    let place = check.word("where", &injection.place, "the place the text was");
    let what = check.line("what", &injection.what);
    check.done()?;
    one(
        "injection",
        [
            ("role", text_value(sender.role.word())),
            ("source", text_value(place)),
            ("text", text_value(what)),
        ],
    )
}

fn park(sender: &Sender, event: &'static str, reason: &str, cause: &str) -> Events {
    one(event, park_fields(sender, reason, cause))
}

fn park_fields(sender: &Sender, reason: &str, cause: &str) -> Vec<(&'static str, Value)> {
    vec![
        ("reason", text_value(reason)),
        ("cause", text_value(cause)),
        ("role", text_value(sender.role.word())),
        ("session", text_value(&sender.session)),
    ]
}

fn paused_cause(why: &str) -> &'static str {
    let word: String = why
        .chars()
        .take_while(|letter| letter.is_alphanumeric() || *letter == '_')
        .collect::<String>()
        .to_lowercase();
    match word.as_str() {
        "stowed" => STOW,
        "held" => "coordinator-hold",
        "offline" => "offline",
        _ => "worker",
    }
}

pub(super) fn one<'field>(
    event: &'static str,
    fields: impl IntoIterator<Item = (&'field str, Value)>,
) -> Events {
    Ok(vec![(
        event,
        fields
            .into_iter()
            .map(|(key, value)| (key.to_owned(), value))
            .collect(),
    )])
}

pub(super) fn text_value(text: &str) -> Value {
    Value::from(text)
}

pub(super) struct Check {
    kind: &'static str,
    problems: Vec<String>,
}

impl Check {
    pub(super) fn new(kind: &'static str) -> Check {
        Check {
            kind,
            problems: Vec::new(),
        }
    }

    pub(super) fn filled<'text>(&mut self, field: &str, text: &'text str) -> &'text str {
        let text = text.trim();
        if text.is_empty() {
            self.problems
                .push(format!("the {} report's {field} is empty", self.kind));
        }
        text
    }

    pub(super) fn line<'text>(&mut self, field: &str, text: &'text str) -> &'text str {
        let text = self.filled(field, text);
        let lines = text.split('\n').count();
        if lines > 1 {
            self.problems.push(format!(
                "the {} report's {field} has {lines} lines, and a report's text is one line, but for an ops session's question or done; send it on one line",
                self.kind
            ));
        }
        text
    }

    pub(super) fn word<'text>(&mut self, field: &str, text: &'text str, whose: &str) -> &'text str {
        let text = self.filled(field, text);
        if text.contains(char::is_whitespace) {
            self.problems.push(format!(
                "the {} report's {field} is one word, {whose}; got '{text}'",
                self.kind
            ));
        }
        text
    }

    pub(super) fn kind(&self) -> &'static str {
        self.kind
    }

    pub(super) fn refuse(&mut self, problem: String) {
        self.problems.push(problem);
    }

    pub(super) fn done(self) -> Result<(), Vec<String>> {
        if self.problems.is_empty() {
            Ok(())
        } else {
            Err(self.problems)
        }
    }
}
