use std::ffi::OsString;
use std::path::{Component, Path, PathBuf};

use std::os::unix::fs::MetadataExt;

use serde_json::{Map, Value, json};
use team_platform::Platform;

const NAME: &str = "session.json";
const LEADS_LOGIN: [&str; 2] = ["GH_CONFIG_DIR", "GH_TOKEN"];

pub(super) struct Session {
    path: PathBuf,
    kept: Map<String, Value>,
    pub(super) worktree: PathBuf,
    home: PathBuf,
}

pub(super) enum Entry {
    Directory(PathBuf),
    File(PathBuf),
}

impl Entry {
    fn value(&self) -> Value {
        match self {
            Entry::Directory(path) => json!({"kind": "dir", "path": path}),
            Entry::File(path) => json!({"kind": "file", "path": path}),
        }
    }
}

fn fields(platform: &dyn Platform, path: &Path) -> Result<Map<String, Value>, String> {
    let shown = path.display();
    let bytes = platform
        .read(path)
        .map_err(|error| format!("{shown} could not be read ({error})"))?
        .ok_or_else(|| format!("{shown} is missing"))?;
    let Ok(Value::Object(fields)) = serde_json::from_slice(&bytes) else {
        return Err(format!("{shown} is no JSON object"));
    };
    Ok(fields)
}

pub(super) fn id(platform: &dyn Platform, dir: &Path) -> Result<String, String> {
    let path = dir.join(NAME);
    fields(platform, &path)?
        .get("session")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty())
        .map(str::to_owned)
        .ok_or_else(|| format!("{} names no session", path.display()))
}

impl Session {
    pub(super) fn read(platform: &dyn Platform, dir: &Path) -> Result<Self, String> {
        let path = dir.join(NAME);
        let kept = fields(platform, &path)?;
        let shown = path.display();
        let named = |key: &str| {
            kept.get(key)
                .and_then(Value::as_str)
                .map(PathBuf::from)
                .filter(|path| path.is_absolute())
                .ok_or_else(|| format!("{shown} names no {key}"))
        };
        let worktree = platform
            .real_path(&named("worktree")?)
            .map_err(|error| format!("the worktree could not be resolved ({error})"))?
            .filter(|worktree| worktree.to_str().is_some())
            .ok_or_else(|| "the worktree is missing or its path is not UTF-8".to_owned())?;
        let home = named("home")?;
        Ok(Self {
            path,
            kept,
            worktree,
            home,
        })
    }

    pub(super) fn scratch(&self) -> PathBuf {
        self.worktree.join(".scratch")
    }

    pub(super) fn git_directory(&self) -> Result<PathBuf, String> {
        self.kept
            .get("git_dir")
            .and_then(Value::as_str)
            .map(PathBuf::from)
            .ok_or_else(|| format!("{} names no git_dir", self.path.display()))
    }

    pub(super) fn owner(&self) -> Result<u32, String> {
        std::fs::metadata(&self.path)
            .map(|found| found.uid())
            .map_err(|error| format!("{} could not be read ({error})", self.path.display()))
    }

    pub(super) fn call(&self, more: &[Entry]) -> Result<String, String> {
        let shown = self.path.display();
        let mut call = self.kept.clone();
        if call.remove("calls") != Some(Value::Bool(true)) {
            return Err(format!("{shown} is no lead's, since it takes no calls"));
        }
        call.get_mut("writes")
            .and_then(Value::as_array_mut)
            .ok_or_else(|| format!("{shown} has no list of writes"))?
            .extend(more.iter().map(Entry::value));
        if let Some(environment) = call.get_mut("env").and_then(Value::as_object_mut) {
            for name in LEADS_LOGIN {
                environment.remove(name);
            }
        }
        Ok(Value::Object(call).to_string())
    }

    pub(super) fn written(
        &self,
        platform: &dyn Platform,
        path: &str,
        cwd: &Path,
    ) -> Result<PathBuf, String> {
        let path = path.trim();
        let named = match path.strip_prefix('~') {
            Some("") => self.home.clone(),
            Some(rest) if rest.starts_with('/') => self.home.join(rest.trim_start_matches('/')),
            Some(_) | None => cwd.join(path),
        };
        resolved(platform, &normal(&named))
    }
}

fn normal(path: &Path) -> PathBuf {
    let mut normal = PathBuf::new();
    for part in path.components() {
        match part {
            Component::ParentDir => {
                normal.pop();
            }
            Component::CurDir => {}
            Component::Prefix(_) | Component::RootDir | Component::Normal(_) => normal.push(part),
        }
    }
    normal
}

pub(super) fn resolved(platform: &dyn Platform, path: &Path) -> Result<PathBuf, String> {
    let shown = path.display();
    let mut missing: Vec<OsString> = Vec::new();
    let mut at = path;
    loop {
        let real = platform
            .real_path(at)
            .map_err(|error| format!("{shown} could not be resolved ({error})"))?;
        if let Some(real) = real {
            return Ok(missing
                .iter()
                .rev()
                .fold(real, |path, name| path.join(name)));
        }
        if std::fs::symlink_metadata(at).is_ok() {
            return Err(format!("{shown} goes through a link to nothing"));
        }
        let (Some(parent), Some(name)) = (at.parent(), at.file_name()) else {
            return Err(format!("{shown} has no directory that exists"));
        };
        missing.push(name.to_owned());
        at = parent;
    }
}
