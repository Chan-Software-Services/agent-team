use team_model::event::{self, BlockedCause, PausedCause, Reported};
use team_model::report::{AllowedWay, Blocked, Failed, Injection, NeedToolkit, Paused, Question};
use team_model::role::Role;

use super::Sender;

pub(super) type Events = Result<Vec<Reported>, Vec<String>>;

pub fn question(sender: &Sender, question: &Question) -> Events {
    let mut check = Check::new("question");
    let mut asked = event::Question::new(sender.role.word().to_owned());
    if sender.role == Role::Ops {
        let text = check.filled("text", &question.text);
        asked.chars = Some(text.chars().count().into());
    } else {
        let text = check.line("text", &question.text);
        asked.text = Some(text.to_owned());
    }
    check.done()?;
    Ok(vec![asked.into()])
}

pub fn blocked(sender: &Sender, blocked: &Blocked) -> Events {
    let mut check = Check::new("blocked");
    let what = check.line("what", &blocked.what);
    let why = check.line("why", &blocked.why);
    check.done()?;
    Ok(vec![blocked_on(sender, format!("{what} {why}"))])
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
    let mut denied = event::Denied::new(
        sender.role.word().to_owned(),
        what.to_owned(),
        why.to_owned(),
    );
    denied.session = Some(sender.session.clone());
    denied.way = way.map(str::to_owned);
    Ok(vec![denied.into()])
}

pub fn need_toolkit(sender: &Sender, need: &NeedToolkit) -> Events {
    let mut check = Check::new("need-toolkit");
    let name = check.word("name", &need.name, "the toolkit's");
    check.done()?;
    Ok(vec![blocked_on(sender, format!("needs toolkit {name}"))])
}

pub fn paused(sender: &Sender, paused: &Paused) -> Events {
    let mut check = Check::new("paused");
    let why = check.line("why", &paused.why);
    let cause = paused_cause(why);
    if paused.work_left.is_some() && cause != PausedCause::Stow {
        check.refuse("the paused report's work_left is taken only with a why of stowed".to_owned());
    }
    check.done()?;
    let mut parked = event::Paused::new(why.to_owned());
    parked.cause = Some(cause);
    parked.role = Some(sender.role.word().to_owned());
    parked.session = Some(sender.session.clone());
    parked.work_left = paused.work_left;
    Ok(vec![parked.into()])
}

pub fn failed(failed: &Failed) -> Events {
    let mut check = Check::new("failed");
    let why = check.line("why", &failed.why);
    check.done()?;
    Ok(vec![event::Failed::new(why.to_owned()).into()])
}

pub fn injection(sender: &Sender, injection: &Injection) -> Events {
    let mut check = Check::new("injection");
    let place = check.word("where", &injection.place, "the place the text was");
    let what = check.line("what", &injection.what);
    check.done()?;
    let found = event::Injection::new(
        sender.role.word().to_owned(),
        place.to_owned(),
        what.to_owned(),
    );
    Ok(vec![found.into()])
}

fn blocked_on(sender: &Sender, reason: String) -> Reported {
    let mut parked = event::Blocked::new(reason);
    parked.cause = Some(BlockedCause::Worker);
    parked.role = Some(sender.role.word().to_owned());
    parked.session = Some(sender.session.clone());
    parked.into()
}

fn paused_cause(why: &str) -> PausedCause {
    let word: String = why
        .chars()
        .take_while(|letter| letter.is_alphanumeric() || *letter == '_')
        .collect::<String>()
        .to_lowercase();
    match word.as_str() {
        "stowed" => PausedCause::Stow,
        "held" => PausedCause::CoordinatorHold,
        "offline" => PausedCause::Offline,
        _ => PausedCause::Worker,
    }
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
