#![cfg(test)]

use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};

use team_api::paths::Paths;
use team_platform::paths::Environment;
use tempfile::TempDir;

fn both(home: &Path, team_home: Option<&str>, runtime: Option<PathBuf>) -> (Paths, Environment) {
    let team_home = team_home.map(OsString::from);
    (
        Paths {
            home: home.to_path_buf(),
            team_home: team_home.clone(),
            runtime: runtime.clone(),
        },
        Environment {
            home: home.to_path_buf(),
            team_home,
            runtime,
            temp: None,
            search_path: None,
        },
    )
}

fn agree(paths: &Paths, environment: &Environment) {
    assert_eq!(paths.config_dir(), environment.config_dir());
    assert_eq!(paths.state_dir(), environment.state_dir());
    assert_eq!(paths.runtime_dir(), environment.runtime_dir());
    assert_eq!(
        paths.team_home().map_err(|error| error.to_string()),
        environment.team_home().map_err(|error| error.to_string())
    );
}

#[test]
fn the_doors_paths_are_teams_paths_in_every_case() {
    let root = TempDir::new().expect("a temporary directory");
    let home = root.path().join("home");
    let records = home.join("records");
    fs::create_dir_all(&records).expect("the records");
    let setting = home.join(".config/agent-team/home");
    let runtimes = [
        None,
        Some(root.path().join("run")),
        Some(PathBuf::from("relative")),
    ];
    let cases: [(Option<&str>, Option<&str>); 7] = [
        (None, None),
        (None, Some("records\nignored\n")),
        (None, Some(records.to_str().expect("a UTF-8 path"))),
        (None, Some("")),
        (None, Some("missing")),
        (Some("/somewhere/named"), Some("records")),
        (Some(""), Some("records")),
    ];
    for runtime in &runtimes {
        for (named, written) in cases {
            if let Some(parent) = setting.parent() {
                fs::create_dir_all(parent).expect("the config directory");
            }
            match written {
                Some(text) => fs::write(&setting, text).expect("the setting"),
                None => {
                    let _absent = fs::remove_file(&setting);
                }
            }
            let (paths, environment) = both(&home, named, runtime.clone());
            agree(&paths, &environment);
        }
    }
}
