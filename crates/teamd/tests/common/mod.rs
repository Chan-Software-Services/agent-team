#![allow(dead_code, reason = "each test file uses its own part of this module")]

use std::fs;
use std::path::{Path, PathBuf};

use team_platform::paths::Environment;
use tempfile::TempDir;

pub fn home() -> TempDir {
    tempfile::Builder::new()
        .prefix("teamd-")
        .tempdir_in(fs::canonicalize("/tmp").expect("/tmp resolves"))
        .expect("a temporary home")
}

pub fn team_cli_env() -> impl Iterator<Item = (&'static str, std::ffi::OsString)> {
    std::env::var_os("TEAM_CLI")
        .map(|cli| ("TEAM_CLI", cli))
        .into_iter()
}

pub fn xdg_runtime_dir(home: &Path) -> PathBuf {
    home.join("run")
}

/// The runtime directory `teamd` serves its socket in, as each OS's adapter reads it: Linux's
/// from `XDG_RUNTIME_DIR`, which the tests set to `xdg_runtime_dir`, macOS's from none.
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

pub fn write_registry(records: &Path, projects: &[(&str, &str)]) {
    let text: String = projects
        .iter()
        .map(|(name, more)| {
            format!(
                "[{name}]\nrepo = \"owner/{name}\"\npath = \"projects/{name}\"\nbase = \"dev\"\ndelivery = \"direct-pr\"\nmerge_method = \"merge\"\nrequired_checks = []\ntask_dir = \".scratch/task\"\ndocs = []\ntoolkits = []\n{more}\n[{name}.pool]\nprovider = \"git\"\n\n"
            )
        })
        .collect();
    fs::create_dir_all(records).expect("the records directory");
    fs::write(records.join("projects.toml"), text).expect("the registry");
}
