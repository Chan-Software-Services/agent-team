#![forbid(unsafe_code)]

pub mod lead;

use std::fmt;
use std::path::PathBuf;

use serde_json::Value;
use team_model::lease::{
    Act, Call, FenceInput, Fenced, LocalLease, Offline, Probe, Reading, Role, Time, Verdict,
    fence_verdict,
};
use team_model::zone::Shown;

pub const CANNOT: &str =
    "a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.";
const OUT_OF_TIME: &str = "a guard that ran out of time judged nothing, so make the same call once more after your own heavy run ends, report a second timeout as BLOCKED, and do not reach it another way.";

const FENCE: Guard = Guard::Fence;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Guard {
    Fence,
    Lead,
}

impl Guard {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Guard::Fence => "team guard fence",
            Guard::Lead => "team guard lead",
        }
    }

    #[must_use]
    pub fn usage(self) -> &'static str {
        match self {
            Guard::Fence => "usage: team guard fence [--coordinator | --assistant]",
            Guard::Lead => "usage: team guard lead --dir <directory> [--prompt <file>]",
        }
    }
}

const CLASSES: [(&str, Act); 9] = [
    ("push", Act::Push),
    ("gh", Act::Gh),
    ("team_write", Act::TeamWrite),
    ("assistant_write", Act::AssistantWrite),
    ("post", Act::Post),
    ("answer", Act::Answer),
    ("wait", Act::Wait),
    ("archive", Act::Archive),
    ("ci_wait", Act::CiWait),
];

const DISCORD: [&str; 3] = [
    "mcp__plugin_discord_discord__reply",
    "mcp__plugin_discord_discord__react",
    "mcp__plugin_discord_discord__edit_message",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Records {
    pub machine: Option<String>,
    pub homeless: Option<String>,
    pub state_dir: PathBuf,
    pub fenced: Option<Fenced>,
    pub offline: Option<Offline>,
    pub record: Reading<LocalLease>,
    pub probe: Reading<Probe>,
    pub now: Time,
    pub zone: Shown,
}

impl Records {
    #[must_use]
    pub fn input(&self) -> FenceInput<'_> {
        FenceInput {
            machine: self.machine.as_deref(),
            homeless: self.homeless.as_deref(),
            state_dir: &self.state_dir,
            fenced: self.fenced.as_ref(),
            offline: self.offline.as_ref(),
            record: &self.record,
            probe: &self.probe,
            now: self.now,
            zone: &self.zone,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReaderFailure {
    TimedOut(String),
    Failed(String),
}

impl fmt::Display for ReaderFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::TimedOut(why) | Self::Failed(why) => f.write_str(why),
        }
    }
}

impl std::error::Error for ReaderFailure {}

pub trait World {
    fn classes(&mut self, input: &[u8]) -> Result<String, ReaderFailure>;
    fn records(&mut self) -> Records;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Pass,
    Refused,
    Undecided,
}

impl Decision {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            Decision::Pass => "pass",
            Decision::Refused => "refused",
            Decision::Undecided => "undecided",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Outcome {
    pub guard: Guard,
    pub checks: Vec<&'static str>,
    pub decision: Decision,
    pub at: Option<String>,
    pub said: Option<String>,
}

impl Outcome {
    #[must_use]
    pub fn pass(guard: Guard, checks: Vec<&'static str>) -> Self {
        Self {
            guard,
            checks,
            decision: Decision::Pass,
            at: None,
            said: None,
        }
    }

    #[must_use]
    pub fn refused(guard: Guard, checks: Vec<&'static str>, at: String, said: String) -> Self {
        Self {
            guard,
            checks,
            decision: Decision::Refused,
            at: Some(at),
            said: Some(said),
        }
    }

    #[must_use]
    pub fn undecided(
        guard: Guard,
        mut checks: Vec<&'static str>,
        at: &'static str,
        why: &str,
    ) -> Self {
        if !checks.contains(&at) {
            checks.push(at);
        }
        Self {
            guard,
            checks,
            decision: Decision::Undecided,
            at: Some(at.to_owned()),
            said: Some(format!("Blocked: {why}")),
        }
    }

    #[must_use]
    pub fn arguments_refused(guard: Guard) -> Self {
        Self {
            guard,
            checks: vec!["arguments"],
            decision: Decision::Undecided,
            at: Some("arguments".to_owned()),
            said: Some(format!("{}: {}", guard.name(), guard.usage())),
        }
    }

    #[must_use]
    pub fn unable(guard: Guard, why: &str) -> Self {
        Self::undecided(guard, vec!["arguments"], "arguments", why)
    }

    #[must_use]
    pub fn stderr(&self) -> String {
        let (Some(at), Some(said)) = (&self.at, &self.said) else {
            return String::new();
        };
        let words = match self.decision {
            Decision::Pass => return String::new(),
            Decision::Refused => "refused at",
            Decision::Undecided => "could not decide at",
        };
        format!(
            "{said}\n{} checks: {}; {words} {at}.\n",
            self.guard.name(),
            self.checks.join(", ")
        )
    }

    #[must_use]
    pub fn report_line(&self) -> Option<String> {
        if self.checks.is_empty() {
            return None;
        }
        let checks = self
            .checks
            .iter()
            .map(|check| Value::from(*check).to_string())
            .collect::<Vec<_>>()
            .join(", ");
        let at = self
            .at
            .as_deref()
            .map_or_else(|| "null".to_owned(), |at| Value::from(at).to_string());
        Some(format!(
            "{{\"guard\": \"{}\", \"verdict\": \"{}\", \"checks\": [{checks}], \"at\": {at}}}\n",
            self.guard.name(),
            self.decision.word()
        ))
    }

    #[must_use]
    pub fn exit_code(&self) -> u8 {
        match self.decision {
            Decision::Pass => 0,
            Decision::Refused | Decision::Undecided => 2,
        }
    }
}

#[must_use]
pub fn fence(role: Role, input: &[u8], world: &mut impl World) -> Outcome {
    let mut checks = vec!["arguments", "input"];
    let value = serde_json::from_slice::<Value>(input).ok();
    let Some(tool) = value
        .as_ref()
        .and_then(Value::as_object)
        .and_then(|object| object.get("tool_name"))
        .and_then(Value::as_str)
    else {
        return Outcome::undecided(
            FENCE,
            checks,
            "input",
            &format!(
                "{} could not read the hook's input (JSON with a tool_name); {CANNOT}",
                FENCE.name()
            ),
        );
    };
    if DISCORD.contains(&tool) {
        return judge(checks, role, Call::DoorPost, world);
    }
    if tool != "Bash" {
        return Outcome::pass(FENCE, checks);
    }
    checks.push("command");
    let Some(command) = value
        .as_ref()
        .and_then(|value| value.pointer("/tool_input/command"))
        .and_then(Value::as_str)
    else {
        return Outcome::undecided(
            FENCE,
            checks,
            "command",
            &format!(
                "{} could not read the Bash call's command (a string at tool_input.command); {CANNOT}",
                FENCE.name()
            ),
        );
    };
    checks.push("triggers");
    if !triggers(command) {
        return Outcome::pass(FENCE, checks);
    }
    checks.push("classes");
    let read = world.classes(input).and_then(|classes| {
        acts(&classes).map_err(|unknown| ReaderFailure::Failed(unknown.to_string()))
    });
    match read {
        Ok(acts) => judge(checks, role, Call::Bash(&acts), world),
        Err(failure) => {
            let ending = match failure {
                ReaderFailure::TimedOut(_) => OUT_OF_TIME,
                ReaderFailure::Failed(_) => CANNOT,
            };
            Outcome::undecided(
                FENCE,
                checks,
                "classes",
                &format!(
                    "{} could not read the command ({failure}); {ending}",
                    FENCE.name()
                ),
            )
        }
    }
}

fn judge(
    mut checks: Vec<&'static str>,
    role: Role,
    call: Call<'_>,
    world: &mut impl World,
) -> Outcome {
    let records = world.records();
    let judged = fence_verdict(&records.input(), role, call);
    checks.extend(judged.checks.iter().map(|check| check.name()));
    match judged.verdict {
        Verdict::Pass => Outcome::pass(FENCE, checks),
        Verdict::Refuse { at, reason } => {
            Outcome::refused(FENCE, checks, at, format!("Blocked: {reason}"))
        }
        Verdict::CannotDecide { at, reason, .. } => Outcome {
            guard: FENCE,
            checks,
            decision: Decision::Undecided,
            at: Some(at.name().to_owned()),
            said: Some(format!("Blocked: {reason}")),
        },
    }
}

#[must_use]
pub fn triggers(command: &str) -> bool {
    let stripped = command.replace("\\\n", "").replace("$\"", "\"");
    let unquoted = stripped
        .chars()
        .filter(|character| !matches!(character, '\'' | '"' | '\\'))
        .collect::<String>();
    let text = format!("{command}\n{unquoted}");
    ["gh", "push", "team-", "post", "conversation"]
        .iter()
        .any(|word| text.contains(word))
        || ["ask", "answer", "inbox"]
            .iter()
            .any(|word| has_word(&text, word))
        || command.contains("$'")
        || in_order(command, &["{", ",", "}"])
        || in_order(command, &["{", "..", "}"])
}

fn has_word(text: &str, word: &str) -> bool {
    let joined = |character: Option<char>| {
        character.is_some_and(|character| {
            character.is_alphanumeric() || matches!(character, '_' | '.' | '-')
        })
    };
    text.match_indices(word).any(|(at, found)| {
        let before = text.get(..at).and_then(|before| before.chars().next_back());
        let after = text
            .get(at + found.len()..)
            .and_then(|after| after.chars().next());
        !joined(before) && !joined(after)
    })
}

fn in_order(text: &str, parts: &[&str]) -> bool {
    let mut rest = text;
    for part in parts {
        let Some((_, after)) = rest.split_once(part) else {
            return false;
        };
        rest = after;
    }
    true
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnknownClass(pub String);

impl fmt::Display for UnknownClass {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "fence_rules.py named a class this team does not know, \"{}\", so the team binary and bin/lib are not of one version",
            self.0
        )
    }
}

impl std::error::Error for UnknownClass {}

pub fn acts(classes: &str) -> Result<Vec<Act>, UnknownClass> {
    classes
        .lines()
        .map(|line| {
            CLASSES
                .iter()
                .find(|(class, _)| *class == line)
                .map(|(_, act)| *act)
                .ok_or_else(|| UnknownClass(line.to_owned()))
        })
        .collect()
}

#[cfg(test)]
mod tests;
