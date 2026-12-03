use std::collections::BTreeMap;
use std::fmt::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, UNIX_EPOCH};

use team_model::error::{Error, Reason};
use team_platform::service::check_name;
use team_platform::{ServiceSpec, ServiceStatus};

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

pub fn systemctl(args: &[&str]) -> Result<String, Error> {
    let command = format!("systemctl --user {}", args.join(" "));
    let failed = |cause: String| {
        Error::unavailable(Reason::ServiceCommandFailed {
            command: command.clone(),
            cause,
        })
    };
    let output = Command::new("systemctl")
        .arg("--user")
        .args(args)
        .stdin(Stdio::null())
        .output()
        .map_err(|error| failed(error.to_string()))?;
    if output.status.success() {
        return Ok(String::from_utf8_lossy(&output.stdout).into_owned());
    }
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
    Err(failed(if stderr.is_empty() {
        output.status.to_string()
    } else {
        stderr
    }))
}

#[must_use]
pub fn user_manager_answers() -> bool {
    Command::new("systemctl")
        .args(["--user", "show", "-p", "Version"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}
