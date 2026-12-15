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
    let body = ledger.strip_suffix(b"\n")?;
    Some(match body.iter().rposition(|byte| *byte == b'\n') {
        Some(newline) => &body[newline + 1..],
        None => body,
    })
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

#[must_use]
pub fn verify(ledger: &[u8]) -> Vec<Break> {
    let mut breaks = Vec::new();
    let mut before = Sha256::new();
    let mut began: Option<usize> = None;
    let mut chained_before: Option<&[u8]> = None;
    for (index, line) in lines(ledger).enumerate() {
        let number = index + 1;
        let parsed = serde_json::from_slice::<Value>(line);
        let is_chained = matches!(&parsed, Ok(Value::Object(object)) if object.contains_key("v"));
        match parsed {
            Ok(Value::Object(object)) if is_chained => {
                began.get_or_insert(number);
                let held = shown(object.get("prev"));
                let (expected, of) = match chained_before {
                    Some(line) => (sha256_hex(line), "the line before"),
                    None => (hex(&before.clone().finalize()), "the ledger before it"),
                };
                if held != expected || !matches!(object.get("prev"), Some(Value::String(_))) {
                    breaks.push(Break {
                        line: number,
                        problem: format!("prev is {held}, but {of} hashes to {expected}"),
                    });
                }
            }
            Ok(Value::Object(_)) => {
                if let Some(start) = began {
                    breaks.push(Break {
                        line: number,
                        problem: format!(
                            "carries no v after the chain began at line {start}, so it was written outside the Rust append"
                        ),
                    });
                }
            }
            Ok(_) | Err(_) => {
                if let Some(start) = began {
                    breaks.push(Break {
                        line: number,
                        problem: format!(
                            "is not a JSON object, so the chain that began at line {start} is broken here"
                        ),
                    });
                }
            }
        }
        before.update(line);
        before.update(b"\n");
        chained_before = is_chained.then_some(line);
    }
    breaks
}
