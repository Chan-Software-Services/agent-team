pub mod inbox;
pub mod notices;
pub mod owes;
pub mod pictures;
pub mod todos;

use std::collections::BTreeSet;
use std::path::Path;

use serde_json::Value;
use team_model::contract::ACT_KEY_FIELD;
use team_model::error::Error;
use team_model::event::{
    self, Answered, BranchRenamed, Conversation, Event, Opened, Waiting, WordVoided, WorktreeAdded,
    WorktreeMoved, WorktreeReturned,
};
use team_model::ids::{DoorRef, ItemId, TaskId, WordId};
use team_model::item::{self, Asked, ItemState};
use team_model::lifecycle::TABLE;
use team_model::store::Store;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: ItemId,
    pub task: TaskId,
    pub state: ItemState,
    pub opened: u64,
    pub changed: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Items {
    held: Store<ItemId, Item>,
    asked: Asked,
}

impl Items {
    #[must_use]
    pub fn new() -> Items {
        Items::default()
    }

    pub fn apply(&mut self, line: u64, event: &Event) -> Option<Result<ItemState, Error>> {
        let (id, input) = self.asked.input(event)?;
        let stepped = item::step(self.get(&id).map(|item| item.state), &id, input);
        if let Ok(state) = stepped {
            self.asked.opened(event, &id);
            match self.held.get_mut(&id) {
                Some(item) => {
                    item.state = state;
                    item.changed = line;
                }
                None => self.held.put(
                    id.clone(),
                    Item {
                        id,
                        task: event.task.clone(),
                        state,
                        opened: line,
                        changed: line,
                    },
                ),
            }
        }
        Some(stepped)
    }

    #[must_use]
    pub fn get(&self, id: &ItemId) -> Option<&Item> {
        self.held.get(id)
    }

    #[must_use]
    pub fn all(&self) -> &[Item] {
        self.held.values()
    }
}

pub const PING_LINE: usize = 200;

const SCRIPT_RULE: &str = "It runs only on a reply in Discord that plainly approves it, such as \"yes\", \"approved\" or \"do it as recommended\", or, by its number on the waiting list, \"<number> yes\".";

#[must_use]
pub fn question_text(raw: &str) -> String {
    raw.trim().to_owned()
}

#[must_use]
pub fn with_script(question: &str, script: &Path, sha256: &str) -> String {
    format!(
        "{question}\n\nScript: {}\nsha256: {sha256}\n{SCRIPT_RULE}",
        script.display()
    )
}

#[must_use]
pub fn first_line(question: &str) -> String {
    question
        .split('\n')
        .next()
        .unwrap_or_default()
        .trim_end()
        .to_owned()
}

#[must_use]
pub fn ops_line(question: &str, task: &TaskId) -> String {
    format!(
        "An ops question of {} characters, in {task}'s thread.",
        question.chars().count()
    )
}

#[must_use]
pub fn ping(task: &TaskId, conversation: &str, line: &str) -> String {
    let shown = if line.chars().count() > PING_LINE {
        let kept: String = line.chars().take(PING_LINE - 3).collect();
        format!("{kept}...")
    } else {
        line.to_owned()
    };
    format!("{task} has a question for you in <#{conversation}>: {shown}")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub n: u32,
    pub text: String,
}

#[must_use]
pub fn numbered_parts(text: &str) -> Vec<Part> {
    let mut parts = Vec::new();
    for line in text.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        let line = unbulleted(line);
        let mut pieces: Vec<String> = Vec::new();
        for (piece, separator) in split_parts(&line) {
            match pieces.last_mut() {
                Some(last) if part(&piece).is_none() => {
                    last.push_str(&separator);
                    last.push_str(&piece);
                }
                Some(_) | None => pieces.push(piece),
            }
        }
        let found: Vec<Part> = pieces.iter().filter_map(|piece| part(piece)).collect();
        for (at, found_part) in found.iter().enumerate() {
            let mut text = found_part.text.clone();
            if text.is_empty() {
                text = found
                    .iter()
                    .skip(at + 1)
                    .map(|later| later.text.clone())
                    .find(|later| !later.is_empty())
                    .unwrap_or_default();
            }
            parts.push(Part {
                n: found_part.n,
                text,
            });
        }
    }
    parts
}

#[must_use]
pub fn text_before_parts(line: &str) -> String {
    let line = line.strip_suffix('\r').unwrap_or(line);
    let mut before = String::new();
    for (piece, separator) in split_parts(&unbulleted(line)) {
        before.push_str(&separator);
        if part(&piece).is_some() {
            break;
        }
        before.push_str(&piece);
    }
    before
}

fn unbulleted(line: &str) -> String {
    let chars: Vec<char> = line.chars().collect();
    let mut at = 0;
    while chars.get(at).is_some_and(|c| c.is_whitespace()) {
        at += 1;
    }
    if !chars.get(at).is_some_and(|c| *c == '-' || *c == '*') {
        return line.to_owned();
    }
    let mut after = at + 1;
    while chars.get(after).is_some_and(|c| c.is_whitespace()) {
        after += 1;
    }
    if after == at + 1 {
        return line.to_owned();
    }
    chars.get(after..).unwrap_or_default().iter().collect()
}

fn word_char(c: Option<&char>) -> bool {
    c.is_some_and(|c| c.is_alphanumeric() || *c == '_')
}

fn skip_space(chars: &[char], mut at: usize) -> usize {
    while chars.get(at).is_some_and(|c| c.is_whitespace()) {
        at += 1;
    }
    at
}

fn separator_at(chars: &[char], at: usize) -> Option<usize> {
    let start = skip_space(chars, at);
    let after = match chars.get(start) {
        Some(',' | ';' | '&') => start + 1,
        Some(_) => {
            let before = start.checked_sub(1).and_then(|before| chars.get(before));
            let word: String = chars
                .get(start..start + 3)
                .unwrap_or_default()
                .iter()
                .collect();
            if word.eq_ignore_ascii_case("and")
                && !word_char(before)
                && !word_char(chars.get(start + 3))
            {
                start + 3
            } else {
                return None;
            }
        }
        None => return None,
    };
    let end = skip_space(chars, after);
    let mut digit = end;
    if chars.get(digit) == Some(&'#') {
        digit += 1;
    }
    let mut digits = digit;
    while chars.get(digits).is_some_and(char::is_ascii_digit) {
        digits += 1;
    }
    let count = digits - digit;
    let closes = match chars.get(digits) {
        None => true,
        Some(c) => " .):,;&-".contains(*c),
    };
    ((1..=3).contains(&count) && closes).then_some(end)
}

fn split_parts(line: &str) -> Vec<(String, String)> {
    let chars: Vec<char> = line.chars().collect();
    let mut pieces = Vec::new();
    let mut separator = String::new();
    let mut start = 0;
    let mut at = 0;
    while at < chars.len() {
        match separator_at(&chars, at) {
            Some(end) => {
                let piece: String = chars.get(start..at).unwrap_or_default().iter().collect();
                pieces.push((piece, separator));
                separator = chars.get(at..end).unwrap_or_default().iter().collect();
                start = end;
                at = end;
            }
            None => at += 1,
        }
    }
    let piece: String = chars.get(start..).unwrap_or_default().iter().collect();
    pieces.push((piece, separator));
    pieces
}

fn part(piece: &str) -> Option<Part> {
    let chars: Vec<char> = piece.trim().chars().collect();
    let mut at = usize::from(chars.first() == Some(&'#'));
    let digits_start = at;
    while chars.get(at).is_some_and(char::is_ascii_digit) {
        at += 1;
    }
    if !(1..=3).contains(&(at - digits_start)) {
        return None;
    }
    let n: u32 = chars
        .get(digits_start..at)
        .unwrap_or_default()
        .iter()
        .collect::<String>()
        .parse()
        .ok()?;
    let spaced = skip_space(&chars, at);
    let rest = |from: usize| -> String {
        chars
            .get(from..)
            .unwrap_or_default()
            .iter()
            .collect::<String>()
            .trim()
            .to_owned()
    };
    let marked = chars
        .get(spaced)
        .is_some_and(|c| ".):-".contains(*c))
        .then(|| {
            let after = spaced + 1;
            let text_at = skip_space(&chars, after);
            (text_at > after || after == chars.len()).then(|| rest(text_at))
        })
        .flatten();
    let text = match marked {
        Some(text) => text,
        None if spaced == chars.len() => String::new(),
        None if spaced > at => rest(spaced),
        None => return None,
    };
    (1..=999).contains(&n).then_some(Part { n, text })
}

#[must_use]
pub fn and_text(words: &[String]) -> String {
    match words.split_last() {
        None => String::new(),
        Some((last, [])) => last.clone(),
        Some((last, rest)) => format!("{} and {last}", rest.join(", ")),
    }
}

#[must_use]
pub fn local_path(path: &str, home: &str) -> String {
    let Some(rest) = path
        .strip_prefix("/home/")
        .or_else(|| path.strip_prefix("/Users/"))
    else {
        return path.to_owned();
    };
    let (user, tail) = rest
        .split_once('/')
        .map_or((rest, ""), |(user, tail)| (user, tail));
    if user.is_empty() {
        return path.to_owned();
    }
    let home = home.trim_end_matches('/');
    if tail.is_empty() && !rest.contains('/') {
        home.to_owned()
    } else {
        format!("{home}/{tail}")
    }
}

#[must_use]
pub fn open_worktrees(events: &[Value], home: &str) -> Vec<String> {
    open_worktrees_by_project(events, home)
        .into_iter()
        .map(|(_, worktree)| worktree)
        .collect()
}

#[must_use]
pub fn open_worktrees_by_project(events: &[Value], home: &str) -> Vec<(String, String)> {
    let field = |event: &Value, name: &str| event.get(name).cloned().unwrap_or(Value::Null);
    let local = |event: &Value, name: &str| match event.get(name) {
        Some(Value::String(path)) => Value::String(local_path(path, home)),
        Some(other) => other.clone(),
        None => Value::Null,
    };
    let mut open: Vec<[Value; 4]> = Vec::new();
    for event in events {
        let worktree = local(event, "worktree");
        let (project, ticket) = (field(event, "project"), field(event, "ticket"));
        match event.get("event").and_then(Value::as_str) {
            Some(Opened::KIND | WorktreeAdded::KIND) => {
                open.push([project, field(event, "branch"), worktree, ticket]);
            }
            Some(WorktreeMoved::KIND) => {
                for entry in &mut open {
                    if entry[0] == project && entry[3] == ticket {
                        entry[2] = worktree.clone();
                    }
                }
            }
            Some(BranchRenamed::KIND) => {
                for entry in &mut open {
                    if entry[0] == project && entry[3].is_null() && ticket.is_null() {
                        entry[1] = field(event, "branch");
                    }
                }
            }
            Some(WorktreeReturned::KIND) => {
                open.retain(|entry| {
                    !(entry[0] == project && entry[3] == ticket && entry[2] == worktree)
                });
            }
            _ => {}
        }
    }
    open.into_iter()
        .filter_map(|[project, _, worktree, _]| {
            Some((
                project.as_str().unwrap_or_default().to_owned(),
                worktree.as_str()?.to_owned(),
            ))
        })
        .collect()
}

#[must_use]
pub fn is_topic(events: &[Value]) -> bool {
    events
        .iter()
        .rev()
        .find(|event| kind(event) == Some(Opened::KIND))
        .and_then(|opened| opened.get("path"))
        .and_then(Value::as_str)
        == Some("topic")
}

#[must_use]
pub fn asked_ids(events: &[Value]) -> Vec<String> {
    let ids: BTreeSet<String> = events
        .iter()
        .filter(|event| kind(event) == Some(event::Asked::KIND))
        .filter_map(|event| event.get("id").and_then(Value::as_str).map(str::to_owned))
        .collect();
    ids.into_iter().collect()
}

#[must_use]
pub fn latest_asked<'a>(events: &'a [Value], id: &str) -> Option<&'a Value> {
    events.iter().rev().find(|event| {
        kind(event) == Some(event::Asked::KIND)
            && event.get("id").and_then(Value::as_str) == Some(id)
    })
}

#[must_use]
pub fn answered_from(events: &[Value], id: &str, message: &str) -> bool {
    events.iter().any(|event| {
        kind(event) == Some(Answered::KIND)
            && event.get("id").and_then(Value::as_str) == Some(id)
            && event.get("message").map(door_id) == Some(message.to_owned())
    })
}

#[must_use]
pub fn holds_answer(events: &[Value], task: &TaskId, id: &str) -> bool {
    let voided: BTreeSet<&str> = events
        .iter()
        .filter(|event| kind(event) == Some(WordVoided::KIND))
        .filter_map(|event| event.get("word").and_then(Value::as_str))
        .collect();
    events.iter().any(|event| {
        let word = event
            .get("message")
            .and_then(|message| DoorRef::read(message).ok())
            .and_then(|message| WordId::of(Answered::KIND, task, &message).ok());
        kind(event) == Some(Answered::KIND)
            && event.get("id").and_then(Value::as_str) == Some(id)
            && word.is_none_or(|word| !voided.contains(word.to_string().as_str()))
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Act<'a> {
    Logged {
        event: &'a Value,
        after: &'a [Value],
    },
    Voided,
}

#[must_use]
pub fn act<'a>(events: &'a [Value], key: &str, word: &str) -> Option<Act<'a>> {
    let mut rest = events.iter();
    let logged =
        rest.find(|event| event.get(ACT_KEY_FIELD.0).and_then(Value::as_str) == Some(key))?;
    let after = rest.as_slice();
    let voided = std::iter::once(logged).chain(after).any(|event| {
        kind(event) == Some(WordVoided::KIND)
            && event.get("word").and_then(Value::as_str) == Some(word)
    });
    Some(if voided {
        Act::Voided
    } else {
        Act::Logged {
            event: logged,
            after,
        }
    })
}

#[must_use]
pub fn answered_by_number(event: &Value, message: &str, item: u32) -> bool {
    kind(event) == Some(Answered::KIND)
        && event.get(ACT_KEY_FIELD.0).is_some()
        && event.get("message").map(door_id) == Some(message.to_owned())
        && event.get("item").and_then(Value::as_u64) == Some(u64::from(item))
}

pub fn answer_text(answer: &str, item: Option<u32>) -> Result<Vec<String>, Vec<u32>> {
    let Some(number) = item else {
        return Ok(vec![answer.to_owned()]);
    };
    let parts = numbered_parts(answer);
    let mine: Vec<String> = parts
        .iter()
        .filter(|part| part.n == number)
        .map(|part| part.text.clone())
        .collect();
    if !mine.is_empty() {
        return Ok(mine);
    }
    let mut named: Vec<u32> = parts.iter().map(|part| part.n).collect();
    named.sort_unstable();
    named.dedup();
    Err(named)
}

#[must_use]
pub fn old_waits(events: &[Value], id: &str) -> Vec<String> {
    let reason = Value::String(format!("ask {id}"));
    TABLE
        .fold(events)
        .parks
        .into_iter()
        .filter(|park| !park.typed && park.kind == Waiting::KIND && park.reason == reason)
        .map(|park| park.id)
        .collect()
}

#[must_use]
pub fn conversations(events: &[Value]) -> Vec<String> {
    events
        .iter()
        .filter(|event| kind(event) == Some(Conversation::KIND))
        .filter_map(|event| event.get("conversation").map(door_id))
        .filter(|id| !id.is_empty())
        .collect()
}

fn kind(event: &Value) -> Option<&str> {
    event.get("event").and_then(Value::as_str)
}

#[must_use]
pub fn door_id(reference: &Value) -> String {
    match reference {
        Value::Object(fields) => fields.get("id").map(door_id).unwrap_or_default(),
        Value::String(id) => id.clone(),
        Value::Number(id) => id.to_string(),
        Value::Null | Value::Bool(_) | Value::Array(_) => String::new(),
    }
}
