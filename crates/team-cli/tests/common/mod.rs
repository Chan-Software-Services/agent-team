use std::path::{Path, PathBuf};

use team_platform::paths::Environment;

pub struct Home {
    _dir: tempfile::TempDir,
    path: PathBuf,
}

impl Home {
    pub fn path(&self) -> &Path {
        &self.path
    }
}

pub fn home() -> Home {
    let dir = tempfile::Builder::new()
        .prefix("t")
        .tempdir_in("/tmp")
        .expect("a directory under /tmp");
    let path = dir.path().canonicalize().expect("the home's own path");
    Home { _dir: dir, path }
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
