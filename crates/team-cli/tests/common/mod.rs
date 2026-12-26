use std::fs;
use std::path::{Path, PathBuf};

use team_platform::paths::Environment;
use tempfile::TempDir;

pub fn home() -> TempDir {
    tempfile::Builder::new()
        .prefix("t")
        .tempdir_in(fs::canonicalize("/tmp").expect("/tmp resolves"))
        .expect("a temporary home")
}

pub fn xdg_runtime_dir(home: &Path) -> PathBuf {
    home.join("run")
}

pub fn runtime_dir(home: &Path) -> PathBuf {
    Environment {
        home: home.to_path_buf(),
        team_home: None,
        runtime: cfg!(target_os = "linux").then(|| xdg_runtime_dir(home)),
        temp: None,
        search_path: None,
    }
    .runtime_dir()
}
