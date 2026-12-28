use std::collections::{BTreeMap, BTreeSet};

use super::{Outcome, on_its_packet};
use crate::cases::{Refusals, Refused};
use crate::consult::{self, Record};
use crate::ids::BodyHash;

pub(super) struct Call<'a> {
    pub(super) record: &'a Record,
    pub(super) case: Option<&'a str>,
    pub(super) tokens: Option<u64>,
}

pub(super) struct Spent<'a> {
    pub(super) calls: Vec<Call<'a>>,
    pub(super) unknown: Option<BTreeSet<String>>,
}

#[derive(Default)]
struct Counts {
    of: BTreeMap<BodyHash, u64>,
    unknown: BTreeMap<String, u64>,
}

fn pair(line: &str) -> Option<(&str, u64)> {
    let mut words = line.split_whitespace();
    let pair = (words.next()?, words.next()?.parse().ok()?);
    words.next().is_none().then_some(pair)
}

fn count(counts: &mut Counts, line: &str, hashes: &[BodyHash]) -> Result<(), String> {
    let (reference, tokens) =
        pair(line).ok_or_else(|| "a line is a record's ref, a space and a count".to_owned())?;
    let second = match consult::resolve_ref(reference, hashes).map_err(|one| one.to_string())? {
        Some(hash) => counts.of.insert(hash.clone(), tokens),
        None => counts.unknown.insert(reference.to_owned(), tokens),
    };
    match second {
        Some(_) => Err("a second count for one record".to_owned()),
        None => Ok(()),
    }
}

fn counts(file: &str, hashes: &[BodyHash]) -> Result<Counts, Refusals> {
    let mut counts = Counts::default();
    let refused: Vec<Refused> = file
        .lines()
        .enumerate()
        .filter(|(_, line)| !line.trim().is_empty())
        .filter_map(|(index, line)| {
            count(&mut counts, line, hashes).err().map(|why| Refused {
                line: index + 1,
                why: format!("the tokens file: {why}"),
            })
        })
        .collect();
    if refused.is_empty() {
        Ok(counts)
    } else {
        Err(Refusals { lines: refused })
    }
}

pub(super) fn spent<'a>(
    tokens: Option<&str>,
    records: &[&'a Record],
    outcomes: &[Outcome<'a>],
) -> Result<Spent<'a>, Refusals> {
    let hashes: Vec<BodyHash> = records.iter().map(|record| record.hash()).collect();
    let counts = tokens.map(|file| counts(file, &hashes)).transpose()?;
    let calls = records
        .iter()
        .zip(&hashes)
        .map(|(record, hash)| Call {
            record,
            case: outcomes
                .iter()
                .find(|outcome| on_its_packet(&outcome.packets, record))
                .map(|outcome| outcome.case.id.as_str()),
            tokens: counts
                .as_ref()
                .and_then(|counts| counts.of.get(hash).copied()),
        })
        .collect();
    Ok(Spent {
        calls,
        unknown: counts.map(|counts| counts.unknown.into_keys().collect()),
    })
}
