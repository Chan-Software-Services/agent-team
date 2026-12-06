use std::path::{Path, PathBuf};

use serde::Serialize;
use team_clock::Timestamp;
use team_model::error::{Error, Reason};
use team_platform::{FileIdentity, Platform, ServiceSpec, ServiceStatus};

use crate::watchdog;

pub const NAME: &str = "agent-team-teamd";

#[must_use]
pub fn code_dir() -> PathBuf {
    let built = Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../.."));
    built.canonicalize().unwrap_or_else(|_| built.to_path_buf())
}

fn text(path: &Path) -> Result<String, Error> {
    path.to_str()
        .map(str::to_owned)
        .ok_or_else(|| Error::refused(Reason::UnitPathUnwritable(path.to_path_buf())))
}

pub fn spec(team_home: &Path, code: &Path, path: &str) -> Result<ServiceSpec, Error> {
    Ok(ServiceSpec {
        name: NAME.to_owned(),
        description: "The agent team's daemon, the one writer of the team home's ledger".to_owned(),
        program: code.join("target/release/teamd"),
        args: vec!["serve".to_owned()],
        environment: vec![
            ("TEAM_HOME".to_owned(), text(team_home)?),
            ("PATH".to_owned(), path.to_owned()),
        ],
        working_directory: None,
        watchdog: Some(watchdog::LIMIT),
    })
}

pub fn install(platform: &dyn Platform, spec: &ServiceSpec) -> Result<String, Error> {
    platform.service_install(spec)?;
    Ok(format!(
        "{NAME} is installed: it runs {} serve",
        spec.program.display()
    ))
}

pub fn uninstall(platform: &dyn Platform) -> Result<String, Error> {
    if !platform.service_status(NAME)?.installed {
        return Ok(format!("{NAME} is not installed; nothing to uninstall"));
    }
    platform.service_uninstall(NAME)?;
    Ok(format!("{NAME} uninstalled"))
}

pub fn start(platform: &dyn Platform) -> Result<String, Error> {
    platform.service_start(NAME)?;
    Ok(format!("{NAME} started"))
}

pub fn stop(platform: &dyn Platform) -> Result<String, Error> {
    if !platform.service_status(NAME)?.installed {
        return Ok(format!("{NAME} is not installed; nothing to stop"));
    }
    platform.service_stop(NAME)?;
    let status = platform.service_status(NAME)?;
    if status.active {
        return Err(Error::unavailable(Reason::ServiceStillActive {
            name: NAME.to_owned(),
            pid: status.main_pid,
        }));
    }
    Ok(format!("{NAME} stopped: its status reads it inactive"))
}

pub fn restart(platform: &dyn Platform) -> Result<String, Error> {
    platform.service_restart(NAME)?;
    Ok(format!("{NAME} restarted"))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ensured {
    Installed,
    Rewritten { restarted: bool },
    Started,
    Restarted,
    Current,
}

impl Ensured {
    #[must_use]
    pub fn line(self) -> String {
        match self {
            Ensured::Installed => format!("teamd installed and started as {NAME}"),
            Ensured::Rewritten { restarted: true } => {
                "teamd's unit rewritten and teamd restarted".to_owned()
            }
            Ensured::Rewritten { restarted: false } => {
                "teamd's unit rewritten and teamd started".to_owned()
            }
            Ensured::Started => "teamd started".to_owned(),
            Ensured::Restarted => {
                "teamd restarted: its process did not run the unit's binary as it is now".to_owned()
            }
            Ensured::Current => "teamd is running and current".to_owned(),
        }
    }
}

fn runs_installed(program: &Path, status: &ServiceStatus) -> Option<bool> {
    if !status.active {
        return None;
    }
    let installed = FileIdentity::of(program)?;
    Some(status.program == Some(installed))
}

fn with_installed_path(platform: &dyn Platform, spec: &ServiceSpec) -> Result<ServiceSpec, Error> {
    let installed = platform.service_environment(NAME)?.unwrap_or_default();
    let Some((_, path)) = installed.iter().find(|(name, _)| name == "PATH") else {
        return Ok(spec.clone());
    };
    let mut kept = spec.clone();
    for (name, value) in &mut kept.environment {
        if name == "PATH" {
            value.clone_from(path);
        }
    }
    Ok(kept)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnitPath {
    Kept,
    Given,
}

pub fn ensure(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    path: UnitPath,
) -> Result<Ensured, Error> {
    let status = platform.service_status(NAME)?;
    if !status.installed {
        platform.service_install(spec)?;
        platform.service_start(NAME)?;
        return Ok(Ensured::Installed);
    }
    let spec = &match path {
        UnitPath::Kept => with_installed_path(platform, spec)?,
        UnitPath::Given => spec.clone(),
    };
    if !platform.service_matches(spec)? {
        platform.service_install(spec)?;
        if status.active {
            platform.service_restart(NAME)?;
        } else {
            platform.service_start(NAME)?;
        }
        return Ok(Ensured::Rewritten {
            restarted: status.active,
        });
    }
    if !status.active {
        platform.service_start(NAME)?;
        return Ok(Ensured::Started);
    }
    if runs_installed(&spec.program, &status) == Some(false) {
        platform.service_restart(NAME)?;
        return Ok(Ensured::Restarted);
    }
    Ok(Ensured::Current)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Report {
    pub installed: bool,
    pub active: bool,
    pub main_pid: Option<u32>,
    pub since: Option<String>,
    pub unit_current: bool,
    pub binary_current: Option<bool>,
    pub current: bool,
    pub watchdog_seconds: Option<u64>,
}

pub fn status(platform: &dyn Platform, spec: &ServiceSpec) -> Result<Report, Error> {
    let status = platform.service_status(NAME)?;
    let unit_current =
        status.installed && platform.service_matches(&with_installed_path(platform, spec)?)?;
    let binary_current = runs_installed(&spec.program, &status);
    let watchdog_seconds = (status.installed && platform.capabilities().service_watchdog)
        .then(|| status.watchdog.map_or(0, |limit| limit.as_secs()));
    Ok(Report {
        installed: status.installed,
        active: status.active,
        main_pid: status.main_pid,
        since: status
            .since
            .and_then(|since| Timestamp::try_from(since).ok())
            .map(|since| format!("{since:.0}")),
        unit_current,
        binary_current,
        current: unit_current && binary_current != Some(false),
        watchdog_seconds,
    })
}

impl Report {
    #[must_use]
    pub fn lines(&self) -> Vec<String> {
        let installed = if self.installed {
            "installed: yes".to_owned()
        } else {
            "installed: no (teamd service ensure installs it)".to_owned()
        };
        let active = match (self.active, self.main_pid, &self.since) {
            (false, _, _) => "active: no".to_owned(),
            (true, Some(pid), Some(since)) => format!("active: yes, pid {pid} since {since}"),
            (true, Some(pid), None) => format!("active: yes, pid {pid}"),
            (true, None, _) => "active: yes".to_owned(),
        };
        let current = if !self.installed || self.current {
            if self.current {
                "current: yes"
            } else {
                "current: no"
            }
            .to_owned()
        } else if !self.unit_current {
            "current: no, its unit is not this checkout's (teamd service ensure rewrites it)"
                .to_owned()
        } else {
            "current: no, its process does not run the unit's binary as it is now (teamd service ensure restarts it)"
                .to_owned()
        };
        let mut lines = vec![installed, active, current];
        if self.installed {
            lines.push(match self.watchdog_seconds {
                Some(0) => "watchdog: none (teamd service ensure rewrites the unit)".to_owned(),
                Some(seconds) => {
                    format!("watchdog: {seconds} s, systemd restarts a teamd that misses it")
                }
                None => format!(
                    "watchdog: teamd's own stall guard, {} s (the service manager keeps none)",
                    watchdog::LIMIT.as_secs()
                ),
            });
        }
        lines
    }
}
