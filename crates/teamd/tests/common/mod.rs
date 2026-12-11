#![allow(dead_code, reason = "each test file uses its own part of this module")]

use std::fs;
use std::path::{Path, PathBuf};

use team_api::paths::Paths;
use tempfile::TempDir;

pub fn home() -> TempDir {
    tempfile::Builder::new()
        .prefix("teamd-")
        .tempdir_in(fs::canonicalize("/tmp").expect("/tmp resolves"))
        .expect("a temporary home")
}

pub fn xdg_runtime_dir(home: &Path) -> PathBuf {
    home.join("run")
}

pub fn runtime_dir(home: &Path) -> PathBuf {
    Paths {
        home: home.to_path_buf(),
        team_home: None,
        runtime: cfg!(target_os = "linux").then(|| xdg_runtime_dir(home)),
    }
    .runtime_dir()
}
