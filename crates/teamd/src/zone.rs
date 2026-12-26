use std::fmt::Display;
use std::sync::Arc;

use serde_json::{Map, Value, json};
use team_api::wire::{ReadWordRequest, ZonePush, ZoneSetAnswer, ZoneSetRequest};
use team_clock::{Clock, SystemClock, Timestamp};
use team_core::sessions::ASSISTANT;
use team_model::error::{Error, TeamdReason, WordReason};
use team_model::zone::{Config, DIGEST_FILE, Daniel, FILE, Shown};
use tokio::sync::Mutex;

use crate::api::Shared;
use crate::{post_sender, posts, words};

const DOES: &str = "sets no zone";
const READ_KIND: &str = "assistant";
const WORD_AGE_SECONDS: i64 = 24 * 60 * 60;

static SETTING: Mutex<()> = Mutex::const_new(());

enum Caller {
    Daniel,
    Assistant,
}

pub async fn set(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: ZoneSetRequest,
) -> Result<ZoneSetAnswer, Error> {
    let caller = caller(&shared, pid).await?;
    Shown::named(&request.zone).map_err(|why| refused(&why))?;
    if let Some(machine) = &request.machine
        && !machine_name(machine)
    {
        return Err(refused(&format!(
            "{machine:?} is not a machine name (letters, digits, `.`, `_` and `-` only)"
        )));
    }
    posts::lease_refusal(&shared, DOES).await?;
    let now = SystemClock.now();
    match (caller, request.from.as_deref()) {
        (Caller::Daniel, _) => {}
        (Caller::Assistant, None) => {
            return Err(refused(
                "the assistant sets Daniel's zone only on Daniel's own message: pass --from <the message's id>",
            ));
        }
        (Caller::Assistant, Some(message)) => word(&shared, message, now).await?,
    }
    let _setting = SETTING.lock().await;
    let platform = Arc::clone(&shared.platform);
    let home = shared.identity.team_home.clone();
    tokio::task::spawn_blocking(move || {
        let read = |name: &str| {
            platform
                .read(&home.join(name))
                .map(|bytes| bytes.map(|bytes| String::from_utf8_lossy(&bytes).into_owned()))
        };
        let files = Files {
            zone: read(FILE)?,
            digest: read(DIGEST_FILE)?,
        };
        let change = files.change(&request, now)?;
        for (name, bytes) in &change.writes {
            let path = home.join(name);
            if let Some(parent) = path.parent() {
                platform.create_dir_all(parent)?;
            }
            platform.replace_atomically(&path, bytes)?;
        }
        Ok(change.answer)
    })
    .await
    .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?
}

async fn caller(shared: &Arc<Shared>, pid: Option<u32>) -> Result<Caller, Error> {
    let Some(pid) = pid else {
        return Err(refused(
            "teamd cannot tell who calls: the socket names no process",
        ));
    };
    match post_sender::named_under(shared, pid).await? {
        None => Ok(Caller::Daniel),
        Some(name) if name == ASSISTANT => Ok(Caller::Assistant),
        Some(name) => Err(refused(&format!(
            "a {name} session keeps no zone: Daniel's word sets it, through the assistant, or Daniel at their own command line"
        ))),
    }
}

async fn word(shared: &Arc<Shared>, message: &str, now: Timestamp) -> Result<(), Error> {
    let since = Timestamp::from_second(now.as_second() - WORD_AGE_SECONDS)
        .map_err(|error| refused(&format!("cannot work out 24 hours back: {error}")))?;
    words::read(
        Arc::clone(shared),
        ReadWordRequest {
            message: message.to_owned(),
            kind: READ_KIND.to_owned(),
            task: None,
            places: Vec::new(),
            since: Some(format!("{since:.0}")),
        },
    )
    .await
    .map(|_| ())
}

fn machine_name(name: &str) -> bool {
    !name.is_empty()
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

struct Files {
    zone: Option<String>,
    digest: Option<String>,
}

struct Change {
    writes: Vec<(&'static str, Vec<u8>)>,
    answer: ZoneSetAnswer,
}

impl Files {
    fn change(&self, request: &ZoneSetRequest, now: Timestamp) -> Result<Change, Error> {
        match &request.machine {
            Some(machine) => self.machine(machine, &request.zone),
            None => self.daniel(&request.zone, now),
        }
    }

    fn machine(&self, machine: &str, zone: &str) -> Result<Change, Error> {
        let Some(text) = &self.zone else {
            return Err(refused(
                "zone.json does not exist yet, so Daniel's zone is not set: run team zone set <zone> first",
            ));
        };
        let current = Daniel::choose(Some(text), None).map_err(|problem| {
            if problem.field == "zone" {
                refused(&format!("{problem}: run team zone set <zone> first"))
            } else {
                fix_by_hand(&problem)
            }
        })?;
        let before = current
            .machines
            .iter()
            .find(|(named, _)| named == machine)
            .map_or("none", |(_, zone)| zone.as_str());
        let line = format!("{machine}'s intended zone: {before} -> {zone}");
        let mut file = object(text)?;
        let machines = file
            .entry("machines")
            .or_insert_with(|| Value::Object(Map::new()));
        if let Value::Object(machines) = machines {
            machines.insert(machine.to_owned(), Value::String(zone.to_owned()));
        }
        Ok(Change {
            writes: vec![(FILE, bytes(&Value::Object(file)))],
            answer: ZoneSetAnswer {
                lines: vec![line],
                push: ZonePush {
                    message: format!("chore: {machine}'s intended zone {zone}"),
                    paths: vec![FILE.to_owned()],
                },
            },
        })
    }

    fn daniel(&self, zone: &str, now: Timestamp) -> Result<Change, Error> {
        let before = match Daniel::choose(self.zone.as_deref(), self.digest.as_deref()) {
            Ok(daniel) => Ok(daniel.shown),
            Err(problem) if problem.field == "zone" => Err(problem),
            Err(problem) => return Err(fix_by_hand(&problem)),
        };
        let after = Shown::named(zone).map_err(|why| refused(&why))?;
        let mut file = match &self.zone {
            Some(text) => object(text)?,
            None => {
                let mut fresh = Map::new();
                fresh.insert("machines".to_owned(), json!({}));
                fresh
            }
        };
        file.shift_insert(0, "zone".to_owned(), Value::String(zone.to_owned()));
        let file = Value::Object(file);
        if before.is_err() {
            Config::parse(&file.to_string()).map_err(|problem| fix_by_hand(&problem))?;
        }
        let mut writes = vec![(FILE, bytes(&file))];
        let mut paths = vec![FILE.to_owned()];
        if let Some(rewritten) = self.digest.as_deref().and_then(without_zone) {
            writes.push((DIGEST_FILE, bytes(&rewritten)));
            paths.push(DIGEST_FILE.to_owned());
        }
        let stamp = after.stamp(now);
        let (old, old_day) = match &before {
            Ok(shown) => (shown.name().to_owned(), Some(shown.day(now))),
            Err(problem) => (problem.to_string(), None),
        };
        let mut lines = vec![format!(
            "Daniel's zone: {old} -> {zone}; now {} {} {zone}",
            stamp.get(..3).unwrap_or_default(),
            after.clock(now),
        )];
        if old_day.as_deref() != Some(after.day(now).as_str()) {
            lines.push(format!("the day is now {}", after.day(now)));
        }
        Ok(Change {
            writes,
            answer: ZoneSetAnswer {
                lines,
                push: ZonePush {
                    message: format!("chore: Daniel's zone {zone}"),
                    paths,
                },
            },
        })
    }
}

fn fix_by_hand(problem: &impl Display) -> Error {
    refused(&format!(
        "{problem}: fix it by hand in the records, then run team zone set"
    ))
}

fn object(text: &str) -> Result<Map<String, Value>, Error> {
    match serde_json::from_str::<Value>(text) {
        Ok(Value::Object(map)) => Ok(map),
        Ok(_) | Err(_) => Err(refused(
            "zone.json is not a JSON object: fix or remove it by hand, then run team zone set",
        )),
    }
}

fn without_zone(text: &str) -> Option<Value> {
    let Ok(Value::Object(mut map)) = serde_json::from_str::<Value>(text) else {
        return None;
    };
    map.shift_remove("zone")?;
    Some(Value::Object(map))
}

fn bytes(value: &Value) -> Vec<u8> {
    let mut text = serde_json::to_string_pretty(value).unwrap_or_default();
    text.push('\n');
    text.into_bytes()
}

fn refused(why: &str) -> Error {
    Error::from(WordReason::WordRefused(why.to_owned()))
}
