use std::path::Path;

use serde::Deserialize;

use crate::error::Error;

pub(crate) const CONFIG_FILE: &str = "comment-check.toml";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Config {
    include: Vec<String>,
    #[serde(default)]
    exclude: Vec<String>,
    adr_dir: Option<String>,
    width: Option<Width>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Width {
    include: Vec<String>,
    #[serde(default)]
    exclude: Vec<String>,
}

impl Config {
    pub(crate) fn read(root: &Path) -> Result<Self, Error> {
        let text = std::fs::read_to_string(root.join(CONFIG_FILE))
            .map_err(|why| Error::new(format!("cannot read {CONFIG_FILE}: {why}")))?;
        let config = Self::parse(&text)?;
        match config.fault(root) {
            None => Ok(config),
            Some(fault) => Err(Error::new(format!("{CONFIG_FILE}: {fault}"))),
        }
    }

    pub(crate) fn parse(text: &str) -> Result<Self, Error> {
        toml::from_str(text).map_err(|why| Error::new(format!("{CONFIG_FILE}: {why}")))
    }

    pub(crate) fn adr_dir(&self) -> Option<&str> {
        self.adr_dir.as_deref()
    }

    pub(crate) fn covers(&self, path: &str) -> bool {
        let held_by = |entries: &[String]| entries.iter().any(|entry| holds(entry, path));
        held_by(&self.include) && !held_by(&self.exclude)
    }

    pub(crate) fn has_width(&self) -> bool {
        self.width.is_some()
    }

    pub(crate) fn width_covers(&self, path: &str) -> bool {
        self.width.as_ref().is_some_and(|width| {
            let held_by = |entries: &[String]| entries.iter().any(|entry| holds(entry, path));
            held_by(&width.include) && !held_by(&width.exclude)
        })
    }

    fn fault(&self, root: &Path) -> Option<String> {
        let include = self.include.iter().map(|entry| ("include", entry));
        let exclude = self.exclude.iter().map(|entry| ("exclude", entry));
        let adr_dir = self.adr_dir.iter().map(|entry| ("adr_dir", entry));
        let width = self.width.iter().flat_map(|width| {
            let include = width.include.iter().map(|entry| ("[width] include", entry));
            include.chain(width.exclude.iter().map(|entry| ("[width] exclude", entry)))
        });
        include
            .chain(exclude)
            .chain(adr_dir)
            .chain(width)
            .find_map(|(key, entry)| {
                let fault = path_fault(root, entry)
                    .or_else(|| (key == "adr_dir").then(|| adr_dir_fault(root, entry))?)?;
                Some(format!("{key}: `{entry}` {fault}"))
            })
    }
}

fn adr_dir_fault(root: &Path, entry: &str) -> Option<&'static str> {
    if !entry.ends_with('/') {
        return Some("names a directory; end it with `/`");
    }
    (!root.join(entry).is_dir()).then_some("is no directory")
}

fn path_fault(root: &Path, entry: &str) -> Option<&'static str> {
    let named = root.join(entry);
    if entry.contains(['*', '?']) || (entry.contains(['[', '{']) && !named.exists()) {
        return Some("is a glob; name a file, or a directory ending `/`");
    }
    if entry.starts_with('/') {
        return Some("starts with `/`; write it from the repository root");
    }
    let segments = || entry.strip_suffix('/').unwrap_or(entry).split('/');
    if segments().any(|segment| segment == "..") {
        return Some("holds a `..` segment");
    }
    if segments().any(|segment| segment.is_empty() || segment == ".") {
        return Some("holds an empty or `.` segment");
    }
    if !entry.ends_with('/') && named.is_dir() {
        return Some("is a directory; end it with `/`");
    }
    None
}

fn holds(entry: &str, path: &str) -> bool {
    if entry.ends_with('/') {
        path.starts_with(entry)
    } else {
        path == entry
    }
}
