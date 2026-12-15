#![cfg(test)]

use std::ffi::OsString;
use std::fs;
use std::path::Path;
use std::process::Command;

use team_api::paths::Paths;
use team_platform::paths::Environment;
use tempfile::TempDir;

fn both(home: &Path, team_home: Option<&str>) -> (Paths, Environment) {
    let team_home = team_home.map(OsString::from);
    (
        Paths {
            home: home.to_path_buf(),
            team_home: team_home.clone(),
            runtime_dir: home.join("run"),
        },
        Environment {
            home: home.to_path_buf(),
            team_home,
            runtime: None,
            temp: None,
            search_path: None,
        },
    )
}

fn agree(paths: &Paths, environment: &Environment) {
    assert_eq!(paths.config_dir(), environment.config_dir());
    assert_eq!(paths.state_dir(), environment.state_dir());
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
    let cases: [(Option<&str>, Option<&str>); 7] = [
        (None, None),
        (None, Some("records\nignored\n")),
        (None, Some(records.to_str().expect("a UTF-8 path"))),
        (None, Some("")),
        (None, Some("missing")),
        (Some("/somewhere/named"), Some("records")),
        (Some(""), Some("records")),
    ];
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
        let (paths, environment) = both(&home, named);
        agree(&paths, &environment);
    }
}

#[test]
fn the_door_refuses_to_start_unless_team_runtime_dir_names_an_absolute_directory() {
    let root = TempDir::new().expect("a temporary directory");
    let home = root.path().join("home");
    let records = home.join("records");
    fs::create_dir_all(&records).expect("the records");
    let refusal = "door-discord: TEAM_RUNTIME_DIR names no absolute directory, so the door cannot find teamd; run teamd service ensure, which writes it into the door's unit\n";
    for runtime_dir in [None, Some(""), Some("relative/run")] {
        let mut door = Command::new(env!("CARGO_BIN_EXE_door-discord"));
        door.env_clear()
            .env("HOME", &home)
            .env("TEAM_HOME", &records)
            .arg("serve");
        if let Some(runtime_dir) = runtime_dir {
            door.env("TEAM_RUNTIME_DIR", runtime_dir);
        }
        let output = door.output().expect("the door runs");
        assert_eq!(output.status.code(), Some(1), "{runtime_dir:?}");
        assert_eq!(
            String::from_utf8_lossy(&output.stderr),
            refusal,
            "{runtime_dir:?}"
        );
        assert!(output.stdout.is_empty(), "{runtime_dir:?}");
    }
}
