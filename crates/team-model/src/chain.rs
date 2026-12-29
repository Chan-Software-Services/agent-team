use std::fmt::Write;

use serde::Serialize;
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
pub struct Break {
    pub line: usize,
    pub problem: String,
}

#[must_use]
pub fn sha256_hex(bytes: &[u8]) -> String {
    hex(&Sha256::digest(bytes))
}

fn hex(digest: &[u8]) -> String {
    digest
        .iter()
        .fold(String::with_capacity(64), |mut text, byte| {
            let _infallible = write!(text, "{byte:02x}");
            text
        })
}

fn chained(line: &[u8]) -> Option<Map<String, Value>> {
    match serde_json::from_slice::<Value>(line) {
        Ok(Value::Object(object)) if object.contains_key("v") => Some(object),
        Ok(_) | Err(_) => None,
    }
}

#[must_use]
pub fn carries_v(line: &[u8]) -> bool {
    chained(line).is_some()
}

#[must_use]
pub fn last_line(ledger: &[u8]) -> Option<&[u8]> {
    ledger
        .strip_suffix(b"\n")?
        .rsplit(|byte| *byte == b'\n')
        .next()
}

#[must_use]
pub fn prev(ledger: &[u8]) -> String {
    match last_line(ledger) {
        Some(line) if carries_v(line) => sha256_hex(line),
        Some(_) | None => sha256_hex(ledger),
    }
}

fn shown(prev: Option<&Value>) -> String {
    match prev {
        Some(Value::String(text)) => text.clone(),
        Some(other) => other.to_string(),
        None => "null".to_owned(),
    }
}

pub fn lines(ledger: &[u8]) -> impl Iterator<Item = &[u8]> {
    let body = ledger.strip_suffix(b"\n").unwrap_or(ledger);
    body.split(|byte| *byte == b'\n')
        .filter(move |_| !ledger.is_empty())
}

#[derive(Debug, Clone)]
pub struct Verifier {
    before: Sha256,
    prev: String,
    began: Option<usize>,
    chained: bool,
    line: usize,
}

impl Default for Verifier {
    fn default() -> Verifier {
        Verifier::new()
    }
}

impl Verifier {
    #[must_use]
    pub fn new() -> Verifier {
        Verifier {
            before: Sha256::new(),
            prev: sha256_hex(b""),
            began: None,
            chained: false,
            line: 0,
        }
    }

    #[must_use]
    pub fn prev(&self) -> &str {
        &self.prev
    }

    pub fn step(&mut self, line: &[u8], parsed: Option<&Value>) -> Option<Break> {
        self.line += 1;
        let object = parsed.and_then(Value::as_object);
        let chained = object.is_some_and(|object| object.contains_key("v"));
        let problem = match object {
            Some(object) if chained => {
                self.began.get_or_insert(self.line);
                self.misplaced(object.get("prev"))
            }
            Some(_) => self.began.map(|start| {
                format!(
                    "carries no v after the chain began at line {start}, so it was written outside the Rust append"
                )
            }),
            None => self.began.map(|start| {
                format!(
                    "is not a JSON object, so the chain that began at line {start} is broken here"
                )
            }),
        };
        self.before.update(line);
        self.before.update(b"\n");
        self.prev = if chained {
            sha256_hex(line)
        } else {
            hex(&self.before.clone().finalize())
        };
        self.chained = chained;
        problem.map(|problem| Break {
            line: self.line,
            problem,
        })
    }

    fn misplaced(&self, prev: Option<&Value>) -> Option<String> {
        if prev.and_then(Value::as_str) == Some(self.prev.as_str()) {
            return None;
        }
        let of = if self.chained {
            "the line before"
        } else {
            "the ledger before it"
        };
        Some(format!(
            "prev is {}, but {of} hashes to {}",
            shown(prev),
            self.prev
        ))
    }
}

#[must_use]
pub fn verify(ledger: &[u8]) -> Vec<Break> {
    let mut verifier = Verifier::new();
    lines(ledger)
        .filter_map(|line| verifier.step(line, serde_json::from_slice(line).ok().as_ref()))
        .collect()
}
