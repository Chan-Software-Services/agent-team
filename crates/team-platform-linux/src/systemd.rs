use std::collections::BTreeMap;
use std::fmt::Write;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

use team_model::error::{Error, Reason};
use team_platform::service::check_name;
use team_platform::{Platform, ProcessSpec, ServiceSpec, ServiceStatus, Stdio};

pub const LIMIT: Duration = Duration::from_secs(10);

const PLAIN: &str = "/_.,=+-";

fn unwritable(path: &Path) -> Error {
    Error::refused(Reason::UnitPathUnwritable(path.to_path_buf()))
}

fn unit_path(path: &Path) -> Result<&str, Error> {
    let text = path.to_str().ok_or_else(|| unwritable(path))?;
    let fits = path.is_absolute()
        && !text.chars().any(char::is_control)
        && !text.ends_with(|character: char| character.is_whitespace() || character == '\\');
    if fits {
        Ok(text)
    } else {
        Err(unwritable(path))
    }
}

fn quoted(text: &str) -> String {
    let mut out = String::from("\"");
    for character in text.chars() {
        match character {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '%' => out.push_str("%%"),
            control if control.is_ascii_control() => {
                let _ = write!(out, "\\x{:02x}", u32::from(control));
            }
            control if control.is_control() => {
                let _ = write!(out, "\\u{:04x}", u32::from(control));
            }
            other => out.push(other),
        }
    }
    out.push('"');
    out
}

fn word(text: &str) -> String {
    let plain = !text.is_empty()
        && text
            .chars()
            .all(|character| character.is_ascii_alphanumeric() || PLAIN.contains(character));
    if plain {
        text.to_owned()
    } else if text == ";" {
        "\\;".to_owned()
    } else {
        quoted(text).replace('$', "$$")
    }
}

fn description(text: &str) -> String {
    text.chars()
        .map(|character| {
            if character.is_control() {
                ' '
            } else {
                character
            }
        })
        .collect::<String>()
        .trim_end_matches(|character: char| character.is_whitespace() || character == '\\')
        .replace('%', "%%")
}

fn check_variable(name: &str) -> Result<(), Error> {
    let mut characters = name.chars();
    let starts = characters
        .next()
        .is_some_and(|first| first.is_ascii_alphabetic() || first == '_');
    if starts && characters.all(|rest| rest.is_ascii_alphanumeric() || rest == '_') {
        Ok(())
    } else {
        Err(Error::refused(Reason::InvalidVariableName(name.to_owned())))
    }
}

pub fn unit_file(spec: &ServiceSpec) -> Result<String, Error> {
    check_name(&spec.name)?;
    let program = unit_path(&spec.program)?;
    let mut exec = vec![word(program)];
    exec.extend(spec.args.iter().map(|arg| word(arg)));
    let mut text = format!(
        "[Unit]\nDescription={}\n\n[Service]\nType=exec\nExecStart={}\n",
        description(&spec.description),
        exec.join(" ")
    );
    if let Some(directory) = &spec.working_directory {
        let directory = unit_path(directory)?;
        let _ = writeln!(text, "WorkingDirectory={}", directory.replace('%', "%%"));
    }
    for (name, value) in &spec.environment {
        check_variable(name)?;
        let _ = writeln!(text, "Environment={}", quoted(&format!("{name}={value}")));
    }
    text.push_str(
        "Restart=always\nRestartSec=2\nKillMode=process\n\n[Install]\nWantedBy=default.target\n",
    );
    Ok(text)
}

fn unquoted(text: &str) -> Option<String> {
    let inner = text.strip_prefix('"')?.strip_suffix('"')?;
    let mut out = String::new();
    let mut characters = inner.chars();
    while let Some(character) = characters.next() {
        match character {
            '\\' => match characters.next()? {
                'n' => out.push('\n'),
                't' => out.push('\t'),
                escape @ ('x' | 'u') => {
                    let width = if escape == 'x' { 2 } else { 4 };
                    let digits: String = characters.by_ref().take(width).collect();
                    out.push(char::from_u32(u32::from_str_radix(&digits, 16).ok()?)?);
                }
                other => out.push(other),
            },
            '%' => {
                if characters.next()? != '%' {
                    return None;
                }
                out.push('%');
            }
            other => out.push(other),
        }
    }
    Some(out)
}

pub fn environment(unit: &str) -> Vec<(String, String)> {
    unit.lines()
        .filter_map(|line| line.strip_prefix("Environment="))
        .filter_map(unquoted)
        .filter_map(|assignment| {
            assignment
                .split_once('=')
                .map(|(name, value)| (name.to_owned(), value.to_owned()))
        })
        .collect()
}

pub fn parse_status(text: &str) -> ServiceStatus {
    let fields: BTreeMap<&str, &str> = text
        .lines()
        .filter_map(|line| line.split_once('='))
        .collect();
    let field = |name: &str| fields.get(name).copied().unwrap_or_default();
    let installed = field("LoadState") == "loaded";
    if !installed || field("ActiveState") != "active" {
        return ServiceStatus {
            installed,
            ..ServiceStatus::NOT_INSTALLED
        };
    }
    ServiceStatus {
        installed,
        active: true,
        main_pid: field("MainPID").parse().ok().filter(|pid| *pid != 0),
        since: field("ActiveEnterTimestamp")
            .strip_prefix('@')
            .and_then(|seconds| seconds.parse().ok())
            .map(|seconds| UNIX_EPOCH + Duration::from_secs(seconds)),
    }
}

pub fn unit_directory(home: &Path) -> PathBuf {
    home.join(".config").join("systemd").join("user")
}

pub fn systemctl(platform: &dyn Platform, args: &[&str]) -> Result<String, Error> {
    run(platform, Path::new("systemctl"), args, LIMIT)
}

fn run(
    platform: &dyn Platform,
    program: &Path,
    args: &[&str],
    limit: Duration,
) -> Result<String, Error> {
    let command = format!("systemctl --user {}", args.join(" "));
    let failed = |cause: String| {
        Error::unavailable(Reason::ServiceCommandFailed {
            command: command.clone(),
            cause,
        })
    };
    let mut spec = ProcessSpec::new(program).args(["--user"]).args(args);
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let child = platform
        .spawn(&spec)
        .map_err(|error| failed(error.to_string()))?;
    let finished = platform.finish(child, Some(limit))?;
    let Some(status) = finished.status else {
        return Err(Error::unavailable(Reason::CommandTimedOut {
            command,
            limit,
        }));
    };
    if status.success() {
        return Ok(finished.stdout);
    }
    let stderr = finished.stderr.trim().to_owned();
    Err(failed(if stderr.is_empty() {
        status.to_string()
    } else {
        stderr
    }))
}

#[must_use]
pub fn user_manager_answers(platform: &dyn Platform) -> bool {
    systemctl(platform, &["show", "-p", "Version"]).is_ok()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::io::ErrorKind;
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::thread;
    use std::time::Instant;

    use team_model::error::{Class, Reason};
    use team_platform::Environment;

    use super::*;
    use crate::LinuxPlatform;

    fn stub(path: &Path, body: &str) {
        fs::write(
            path,
            format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{body}"),
        )
        .expect("the stub is written");
        fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("the stub runs");
        for _ in 0..500 {
            match Command::new(path).arg("probe").status() {
                Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                    thread::sleep(Duration::from_millis(10));
                }
                status => {
                    assert!(
                        status.expect("the stub starts").success(),
                        "the stub probes"
                    );
                    return;
                }
            }
        }
        panic!("{} stayed open for writing", path.display());
    }

    #[test]
    fn a_systemctl_past_its_limit_is_stopped_and_unavailable() {
        let root = tempfile::tempdir().expect("a temporary directory");
        let program = root.path().join("systemctl");
        stub(&program, "exec sleep 600\n");
        let platform = LinuxPlatform::new(Environment::inside(root.path()));
        let limit = Duration::from_millis(200);
        let started = Instant::now();
        let error = run(&platform, &program, &["show", "teamd.service"], limit)
            .expect_err("a wedged user manager");
        assert!(
            started.elapsed() < LIMIT,
            "it waited {:?}",
            started.elapsed()
        );
        assert_eq!(error.class, Class::Unavailable);
        assert!(
            matches!(
                &error.reason,
                Reason::CommandTimedOut { command, limit: waited }
                    if command == "systemctl --user show teamd.service" && *waited == limit
            ),
            "{error}"
        );
    }

    #[test]
    fn a_failing_systemctl_says_its_last_words() {
        let root = tempfile::tempdir().expect("a temporary directory");
        let program = root.path().join("systemctl");
        stub(
            &program,
            "echo \"$@\"; echo 'Unit teamd.service not found.' >&2; exit 5\n",
        );
        let platform = LinuxPlatform::new(Environment::inside(root.path()));
        let error =
            run(&platform, &program, &["start", "teamd.service"], LIMIT).expect_err("no such unit");
        assert_eq!(
            error.to_string(),
            Error::unavailable(Reason::ServiceCommandFailed {
                command: "systemctl --user start teamd.service".to_owned(),
                cause: "Unit teamd.service not found.".to_owned(),
            })
            .to_string()
        );
        stub(&program, "echo \"$@\"\n");
        assert_eq!(
            run(&platform, &program, &["show", "-p", "Version"], LIMIT).expect("it answers"),
            "--user show -p Version\n"
        );
    }
}
