#![cfg(target_os = "linux")]

use std::path::PathBuf;
use std::process::Command;
use std::time::{Duration, UNIX_EPOCH};

use team_model::error::{Class, Reason};
use team_platform::{Environment, Platform, ServiceSpec, ServiceStatus};
use team_platform_linux::LinuxPlatform;
use team_platform_linux::systemd::{environment, parse_status, unit_file};

fn spec() -> ServiceSpec {
    ServiceSpec {
        name: "teamd".to_owned(),
        description: "agent-team's daemon, 100% up\nalways".to_owned(),
        program: PathBuf::from("/home/someone/.local/bin/teamd"),
        args: vec![
            "run".to_owned(),
            "--home=/srv/team".to_owned(),
            "/srv/team home".to_owned(),
            "$HOME".to_owned(),
            String::new(),
            "say \"hi\"\\now".to_owned(),
            ";".to_owned(),
        ],
        environment: vec![
            ("TEAM_HOME".to_owned(), "/srv/team".to_owned()),
            ("NOTE".to_owned(), "say \"hi\" 50%\tthen\nstop".to_owned()),
        ],
        working_directory: Some(PathBuf::from("/srv/team home")),
    }
}

#[test]
fn the_unit_file_says_exactly_what_the_spec_gives() {
    let expected = concat!(
        "[Unit]\n",
        "Description=agent-team's daemon, 100%% up always\n",
        "\n",
        "[Service]\n",
        "Type=exec\n",
        "ExecStart=/home/someone/.local/bin/teamd run --home=/srv/team \"/srv/team home\" ",
        "\"$$HOME\" \"\" \"say \\\"hi\\\"\\\\now\" \\;\n",
        "WorkingDirectory=/srv/team home\n",
        "Environment=\"TEAM_HOME=/srv/team\"\n",
        "Environment=\"NOTE=say \\\"hi\\\" 50%%\\tthen\\nstop\"\n",
        "Restart=always\n",
        "RestartSec=2\n",
        "KillMode=process\n",
        "\n",
        "[Install]\n",
        "WantedBy=default.target\n",
    );
    assert_eq!(unit_file(&spec()).expect("the unit file"), expected);
}

#[test]
fn a_unit_files_environment_reads_back_as_the_spec_gave_it() {
    let tricky = ServiceSpec {
        environment: vec![
            ("TEAM_HOME".to_owned(), "/srv/team".to_owned()),
            (
                "NOTE".to_owned(),
                "say \"hi\" 50%\tthen\nstop \\ $x".to_owned(),
            ),
            ("CONTROL".to_owned(), "a\u{1}b\u{85}c".to_owned()),
            ("EMPTY".to_owned(), String::new()),
            ("EQUALS".to_owned(), "a=b".to_owned()),
        ],
        ..spec()
    };
    let text = unit_file(&tricky).expect("the unit file");
    assert_eq!(environment(&text), tricky.environment);
    assert_eq!(
        environment("[Service]\nEnvironment=unquoted\nEnvironment=\"bad%x\"\n"),
        Vec::new()
    );
}

#[test]
fn a_unit_without_a_directory_or_variables_has_no_such_line() {
    let bare = ServiceSpec {
        args: Vec::new(),
        environment: Vec::new(),
        working_directory: None,
        ..spec()
    };
    let text = unit_file(&bare).expect("the unit file");
    assert!(text.contains("ExecStart=/home/someone/.local/bin/teamd\n"));
    assert!(!text.contains("WorkingDirectory="));
    assert!(!text.contains("Environment="));
}

#[test]
fn a_unit_refuses_what_it_cannot_say() {
    let relative = ServiceSpec {
        program: PathBuf::from("teamd"),
        ..spec()
    };
    let control = ServiceSpec {
        working_directory: Some(PathBuf::from("/srv/team\nExecStartPre=/bin/false")),
        ..spec()
    };
    for (unwritable, path) in [
        (relative, PathBuf::from("teamd")),
        (control, PathBuf::from("/srv/team\nExecStartPre=/bin/false")),
    ] {
        let refused = unit_file(&unwritable).expect_err("an unwritable path");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, Reason::UnitPathUnwritable(path));
    }
    for name in ["1TEAM", "TEAM HOME", "TEAM=HOME", ""] {
        let variable = ServiceSpec {
            environment: vec![(name.to_owned(), "x".to_owned())],
            ..spec()
        };
        let refused = unit_file(&variable).expect_err("a bad variable name");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, Reason::InvalidVariableName(name.to_owned()));
    }
    let named = ServiceSpec {
        name: "../teamd".to_owned(),
        ..spec()
    };
    assert_eq!(
        unit_file(&named).expect_err("a bad name").reason,
        Reason::InvalidServiceName("../teamd".to_owned())
    );
}

#[test]
fn a_status_is_read_from_systemctl_show() {
    let running =
        "MainPID=4321\nLoadState=loaded\nActiveState=active\nActiveEnterTimestamp=@1764681234\n";
    assert_eq!(
        parse_status(running),
        ServiceStatus {
            installed: true,
            active: true,
            main_pid: Some(4321),
            since: Some(UNIX_EPOCH + Duration::from_secs(1_764_681_234)),
        }
    );
    let stopped =
        "MainPID=0\nLoadState=loaded\nActiveState=inactive\nActiveEnterTimestamp=@1764681234\n";
    assert_eq!(
        parse_status(stopped),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    let missing = "MainPID=0\nLoadState=not-found\nActiveState=inactive\nActiveEnterTimestamp=\n";
    assert_eq!(parse_status(missing), ServiceStatus::NOT_INSTALLED);
}

#[test]
fn a_service_survives_a_logout_when_its_user_lingers() {
    let user = Command::new("id").arg("-un").output().expect("id runs");
    let user = String::from_utf8(user.stdout).expect("a UTF-8 user name");
    let lingers = PathBuf::from("/var/lib/systemd/linger")
        .join(user.trim())
        .exists();
    let platform = LinuxPlatform::new(Environment::inside(&std::env::temp_dir()));
    assert_eq!(platform.capabilities().service_survives_logout, lingers);
}
