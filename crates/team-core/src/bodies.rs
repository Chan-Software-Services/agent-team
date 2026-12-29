use std::collections::HashSet;
use std::fmt;
use std::path::Path;
use std::time::{Duration, SystemTime};

use team_model::error::{Error, ItemReason, Reason};
use team_model::ids::BodyHash;
use team_platform::Platform;

use crate::writer::{self, Batch, Batched, Writer};

pub const STORE: &str = "proposals";
const ORPHAN_KEPT: Duration = Duration::from_secs(24 * 60 * 60);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Changed {
    pub named: BodyHash,
    pub holds: BodyHash,
}

impl Changed {
    fn reason(&self) -> Reason {
        Reason::from(ItemReason::BodyChanged {
            named: self.named.clone(),
            holds: self.holds.clone(),
        })
    }
}

impl fmt::Display for Changed {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.reason().fmt(formatter)
    }
}

enum Found {
    Nothing,
    Whole(Vec<u8>),
    Changed(Changed),
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Store {
    pub whole: HashSet<BodyHash>,
    pub changed: Vec<Changed>,
}

impl Store {
    #[must_use]
    pub fn fault(&self, body: &BodyHash) -> Option<String> {
        if self.whole.contains(body) {
            return None;
        }
        Some(
            self.changed
                .iter()
                .find(|changed| changed.named == *body)
                .map_or_else(|| format!("{} is missing", name(body)), ToString::to_string),
        )
    }
}

#[must_use]
pub fn name(hash: &BodyHash) -> String {
    name_in(STORE, hash)
}

#[must_use]
pub fn name_in(store: &str, hash: &BodyHash) -> String {
    format!("{store}/{hash}.md")
}

fn named(file: &Path) -> Option<BodyHash> {
    let name = file.file_name()?.to_str()?.strip_suffix(".md")?;
    BodyHash::new(name).ok()
}

fn find(
    platform: &dyn Platform,
    home: &Path,
    store: &str,
    hash: &BodyHash,
) -> Result<Found, Error> {
    Ok(match platform.read(&home.join(name_in(store, hash)))? {
        None => Found::Nothing,
        Some(bytes) => {
            let holds = BodyHash::of(&bytes);
            if holds == *hash {
                Found::Whole(bytes)
            } else {
                Found::Changed(Changed {
                    named: hash.clone(),
                    holds,
                })
            }
        }
    })
}

pub fn read(
    platform: &dyn Platform,
    home: &Path,
    hash: &BodyHash,
) -> Result<Option<Vec<u8>>, Error> {
    read_in(platform, home, STORE, hash)
}

pub fn read_in(
    platform: &dyn Platform,
    home: &Path,
    store: &str,
    hash: &BodyHash,
) -> Result<Option<Vec<u8>>, Error> {
    Ok(match find(platform, home, store, hash)? {
        Found::Whole(bytes) => Some(bytes),
        Found::Nothing | Found::Changed(_) => None,
    })
}

pub fn write(platform: &dyn Platform, home: &Path, body: &[u8]) -> Result<BodyHash, Error> {
    write_in(platform, home, STORE, body)
}

pub fn write_in(
    platform: &dyn Platform,
    home: &Path,
    store: &str,
    body: &[u8],
) -> Result<BodyHash, Error> {
    let hash = BodyHash::of(body);
    match find(platform, home, store, &hash)? {
        Found::Whole(_) => {}
        Found::Changed(changed) => return Err(Error::from(changed.reason())),
        Found::Nothing => {
            platform.create_dir_all(&home.join(store))?;
            platform.replace_atomically(&home.join(name_in(store, &hash)), body)?;
        }
    }
    Ok(hash)
}

pub fn restored(platform: &dyn Platform, home: &Path, body: &[u8]) -> Result<bool, Error> {
    match find(platform, home, STORE, &BodyHash::of(body))? {
        Found::Whole(_) | Found::Changed(_) => Ok(false),
        Found::Nothing => {
            writer::holding(platform)?;
            write(platform, home, body)?;
            Ok(true)
        }
    }
}

pub fn append(
    platform: &dyn Platform,
    writer: &mut Writer,
    bodies: &[impl AsRef<[u8]>],
    batch: &Batch,
    gone: &dyn Fn() -> bool,
) -> Result<Batched, Error> {
    append_in(platform, writer, STORE, bodies, batch, gone)
}

pub fn append_in(
    platform: &dyn Platform,
    writer: &mut Writer,
    store: &str,
    bodies: &[impl AsRef<[u8]>],
    batch: &Batch,
    gone: &dyn Fn() -> bool,
) -> Result<Batched, Error> {
    writer::holding(platform)?;
    for body in bodies {
        write_in(platform, writer.home(), store, body.as_ref())?;
    }
    writer.append_all_unless_gone(platform, batch, gone)
}

pub fn check(platform: &dyn Platform, home: &Path) -> Result<Store, Error> {
    let mut store = Store::default();
    for hash in platform
        .files_in(&home.join(STORE))?
        .iter()
        .filter_map(|file| named(file))
    {
        match find(platform, home, STORE, &hash)? {
            Found::Whole(_) => {
                store.whole.insert(hash);
            }
            Found::Changed(changed) => store.changed.push(changed),
            Found::Nothing => {}
        }
    }
    Ok(store)
}

pub fn sweep(
    platform: &dyn Platform,
    home: &Path,
    kept: &HashSet<BodyHash>,
    now: SystemTime,
    removed: &mut dyn FnMut(&str),
) -> Result<(), Error> {
    for file in platform.files_in(&home.join(STORE))? {
        if named(&file).is_some_and(|hash| kept.contains(&hash)) {
            continue;
        }
        let old = platform.file_state(&file)?.is_some_and(|state| {
            now.duration_since(state.modified)
                .is_ok_and(|age| age > ORPHAN_KEPT)
        });
        if old {
            platform.remove(&file)?;
            removed(&format!(
                "{STORE}/{}",
                file.file_name().unwrap_or_default().to_string_lossy()
            ));
        }
    }
    Ok(())
}
