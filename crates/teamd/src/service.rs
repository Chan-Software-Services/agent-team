use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use team_api::client::{ANSWER_WAIT, Client};
use team_clock::Timestamp;
use team_model::error::{Error, LastLook, PlatformReason, Reason, TeamdReason};
use team_platform::{FileIdentity, Platform, STOP_LIMIT, ServiceSpec, ServiceStatus};

use team_model::ids::DoorKind;

use crate::doors;
use crate::watchdog;

mod serve;
mod writing;

pub use serve::{Flow, Outside, Parts, Running, log_tokens, serve_on};

pub const NAME: &str = "agent-team-teamd";
pub const DOOR_NAME: &str = "agent-team-door-discord";
pub const SERVE_LIMIT: Duration = Duration::from_secs(90);
const NO_PROCESS_LIMIT: Duration = Duration::from_secs(5);
const SHORTEST_LOOK: Duration = Duration::from_secs(1);
const RETRY_EVERY: Duration = Duration::from_millis(100);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unit {
    Teamd,
    DoorDiscord,
}

impl Unit {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Unit::Teamd => NAME,
            Unit::DoorDiscord => DOOR_NAME,
        }
    }

    #[must_use]
    pub fn program(self) -> &'static str {
        match self {
            Unit::Teamd => "teamd",
            Unit::DoorDiscord => "door-discord",
        }
    }
}

fn text(path: &Path) -> Result<String, Error> {
    path.to_str()
        .map(str::to_owned)
        .ok_or_else(|| Error::from(PlatformReason::UnitPathUnwritable(path.to_path_buf())))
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
        stop_limit: Some(STOP_LIMIT),
    })
}

pub fn door_spec(team_home: &Path, runtime_dir: &Path, code: &Path) -> Result<ServiceSpec, Error> {
    Ok(ServiceSpec {
        name: DOOR_NAME.to_owned(),
        description: "The agent team's Discord door, which runs teamd's Discord jobs".to_owned(),
        program: code.join("target/release/door-discord"),
        args: vec!["serve".to_owned()],
        environment: vec![
            ("TEAM_HOME".to_owned(), text(team_home)?),
            ("TEAM_RUNTIME_DIR".to_owned(), text(runtime_dir)?),
        ],
        working_directory: None,
        watchdog: None,
        stop_limit: None,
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

#[must_use]
pub fn log_directory(platform: &dyn Platform) -> PathBuf {
    platform.state_dir().join("teamd")
}

fn served_home(platform: &dyn Platform) -> Result<PathBuf, Error> {
    let named = platform
        .service_environment(NAME)?
        .unwrap_or_default()
        .into_iter()
        .find_map(|(name, value)| (name == "TEAM_HOME").then(|| PathBuf::from(value)));
    named.map_or_else(|| platform.team_home(), Ok)
}

fn look(runtime_dir: &Path, home: &Path, wait: Duration) -> LastLook {
    match Client::connect_within(runtime_dir, home, wait) {
        Ok(client) => LastLook::Teamd(client.hello().pid),
        Err(error)
            if matches!(
                error.as_local(),
                Some(Error {
                    reason: Reason::Teamd(TeamdReason::TeamdNotRunning(_)),
                    ..
                })
            ) =>
        {
            LastLook::NotRunning
        }
        Err(error) => LastLook::Failed(error.to_string()),
    }
}

struct Cut {
    by: Error,
    before: Option<u32>,
}

pub fn wait_until_it_serves(platform: &dyn Platform, limit: Duration) -> Result<(), Error> {
    wait_after(platform, None, limit, STOP_LIMIT)
}

fn still_active(status: &ServiceStatus) -> Error {
    Error::from(PlatformReason::ServiceStillActive {
        name: NAME.to_owned(),
        pid: status.main_pid,
    })
}

fn wait_after(
    platform: &dyn Platform,
    cut: Option<Cut>,
    limit: Duration,
    drain: Duration,
) -> Result<(), Error> {
    let home = served_home(platform)?;
    let runtime_dir = platform.runtime_dir();
    let before = cut.as_ref().and_then(|cut| cut.before);
    let asked = Instant::now();
    let mut began = asked;
    let mut started = None;
    loop {
        let status = platform.service_status(NAME)?;
        if status.stopping && before.is_some() && status.main_pid == before {
            if asked.elapsed() >= drain {
                return Err(still_active(&status));
            }
            thread::sleep(RETRY_EVERY);
            began = Instant::now();
            continue;
        }
        let shown = status.main_pid;
        let pid = shown.filter(|pid| Some(*pid) != before);
        started = started.or(pid);
        let left = limit.saturating_sub(began.elapsed());
        let socket = look(&runtime_dir, &home, left.clamp(SHORTEST_LOOK, ANSWER_WAIT));
        if pid.is_some_and(|pid| socket == LastLook::Teamd(pid)) {
            return Ok(());
        }
        let waited = began.elapsed();
        let untouched = started.is_none() && shown == before && waited >= NO_PROCESS_LIMIT;
        if untouched && let Some(cut) = cut {
            return Err(cut.by);
        }
        if untouched || pid != started {
            return Err(Error::from(TeamdReason::TeamdEndedAtStart {
                log: log_directory(platform),
                socket,
            }));
        }
        if waited >= limit {
            return Err(Error::from(TeamdReason::TeamdServesLate {
                seconds: limit.as_secs(),
                log: log_directory(platform),
                socket,
            }));
        }
        thread::sleep(RETRY_EVERY);
    }
}

fn unless_it_goes_on(
    platform: &dyn Platform,
    before: Option<u32>,
    answer: Result<(), Error>,
) -> Result<Option<Cut>, Error> {
    match answer {
        Ok(()) => Ok(None),
        Err(by)
            if matches!(
                by.reason,
                Reason::Platform(PlatformReason::CommandTimedOut { .. })
            ) && platform.capabilities().service_command_goes_on =>
        {
            Ok(Some(Cut { by, before }))
        }
        Err(by) => Err(by),
    }
}

fn start_unit(platform: &dyn Platform, name: &str) -> Result<Option<Cut>, Error> {
    let status = platform.service_status(name)?;
    let before = status.main_pid.filter(|_| status.stopping);
    unless_it_goes_on(platform, before, platform.service_start(name))
}

fn restart_unit(platform: &dyn Platform, name: &str) -> Result<Option<Cut>, Error> {
    let before = platform.service_status(name)?.main_pid;
    unless_it_goes_on(platform, before, platform.service_restart(name))
}

pub fn start(platform: &dyn Platform) -> Result<String, Error> {
    let cut = start_unit(platform, NAME)?;
    wait_after(platform, cut, SERVE_LIMIT, STOP_LIMIT)?;
    Ok(format!("{NAME} started"))
}

pub fn stop(platform: &dyn Platform, limit: Duration) -> Result<String, Error> {
    let status = platform.service_status(NAME)?;
    if !status.installed {
        return Ok(format!("{NAME} is not installed; nothing to stop"));
    }
    let asked = Instant::now();
    if unless_it_goes_on(platform, status.main_pid, platform.service_stop(NAME))?.is_some() {
        while platform.service_status(NAME)?.stopping && asked.elapsed() < limit {
            thread::sleep(RETRY_EVERY);
        }
    }
    let status = platform.service_status(NAME)?;
    if status.active || status.stopping {
        return Err(still_active(&status));
    }
    Ok(format!("{NAME} stopped: its status reads it inactive"))
}

pub fn restart(platform: &dyn Platform) -> Result<String, Error> {
    restart_within(platform, STOP_LIMIT)
}

pub fn restart_within(platform: &dyn Platform, limit: Duration) -> Result<String, Error> {
    let cut = restart_unit(platform, NAME)?;
    wait_after(platform, cut, SERVE_LIMIT, limit)?;
    Ok(format!("{NAME} restarted"))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ensured {
    Installed,
    Rewritten { restarted: bool },
    Started,
    Restarted,
    TokenRead,
    Current,
}

impl Ensured {
    #[must_use]
    pub fn line(self, unit: Unit) -> String {
        let program = unit.program();
        match self {
            Ensured::Installed => format!("{program} installed and started as {}", unit.name()),
            Ensured::Rewritten { restarted: true } => {
                format!("{program}'s unit rewritten and {program} restarted")
            }
            Ensured::Rewritten { restarted: false } => {
                format!("{program}'s unit rewritten and {program} started")
            }
            Ensured::Started => format!("{program} started"),
            Ensured::Restarted => format!(
                "{program} restarted: its process did not run the unit's binary as it is now"
            ),
            Ensured::TokenRead => {
                format!("{program} restarted: it had not read the door's new token")
            }
            Ensured::Current => format!("{program} is running and current"),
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
    let installed = platform
        .service_environment(&spec.name)?
        .unwrap_or_default();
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

fn unbuilt(spec: &ServiceSpec) -> Option<TeamdReason> {
    if spec.program.is_file() {
        return None;
    }
    Some(TeamdReason::ServiceBinaryMissing {
        binary: spec.program.file_name()?.to_string_lossy().into_owned(),
        checkout: spec.program.ancestors().nth(3)?.to_path_buf(),
    })
}

pub fn ensure(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    path: UnitPath,
) -> Result<Ensured, Error> {
    match ensure_unit(platform, spec, path)? {
        (_, Some(cut)) => Err(cut.by),
        (ensured, None) => Ok(ensured),
    }
}

fn ensure_unit(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    path: UnitPath,
) -> Result<(Ensured, Option<Cut>), Error> {
    let name = &spec.name;
    let status = platform.service_status(name)?;
    if let Some(missing) = unbuilt(spec) {
        if status.installed && !status.active {
            platform.service_stop(name)?;
        }
        return Err(Error::from(missing));
    }
    if !status.installed {
        platform.service_install(spec)?;
        let cut = start_unit(platform, name)?;
        return Ok((Ensured::Installed, cut));
    }
    let spec = &match path {
        UnitPath::Kept => with_installed_path(platform, spec)?,
        UnitPath::Given => spec.clone(),
    };
    if !platform.service_matches(spec)? {
        platform.service_install(spec)?;
        let cut = if status.active {
            restart_unit(platform, name)?
        } else {
            start_unit(platform, name)?
        };
        let restarted = status.active;
        return Ok((Ensured::Rewritten { restarted }, cut));
    }
    if !status.active {
        let cut = start_unit(platform, name)?;
        return Ok((Ensured::Started, cut));
    }
    if runs_installed(&spec.program, &status) == Some(false) {
        let cut = restart_unit(platform, name)?;
        return Ok((Ensured::Restarted, cut));
    }
    Ok((Ensured::Current, None))
}

pub fn require_installed(platform: &dyn Platform) -> Result<(), Error> {
    for unit in [Unit::Teamd, Unit::DoorDiscord] {
        if !platform.service_status(unit.name())?.installed {
            return Err(Error::from(TeamdReason::ServiceRefused(format!(
                "{} is not installed, and an install is Daniel's to allow",
                unit.program()
            ))));
        }
    }
    Ok(())
}

pub fn ensure_all(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    door_spec: &ServiceSpec,
    path: UnitPath,
) -> (Result<Ensured, Error>, Result<Ensured, Error>) {
    let teamd = ensure_within(platform, spec, path, STOP_LIMIT);
    (teamd, ensure(platform, door_spec, UnitPath::Kept))
}

pub fn ensure_within(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    path: UnitPath,
    limit: Duration,
) -> Result<Ensured, Error> {
    let mut written = false;
    for door in DoorKind::ALL {
        written |= doors::write_token(platform, *door, false)?;
    }
    let (mut teamd, mut cut) = ensure_unit(platform, spec, path)?;
    if teamd == Ensured::Current && (written || token_unread(platform)?) {
        cut = restart_unit(platform, NAME)?;
        teamd = Ensured::TokenRead;
    }
    wait_after(platform, cut, SERVE_LIMIT, limit)?;
    Ok(teamd)
}

fn token_unread(platform: &dyn Platform) -> Result<bool, Error> {
    let Some(started) = platform.service_status(NAME)?.since else {
        return Ok(false);
    };
    for door in DoorKind::ALL {
        let written = platform.file_state(&doors::token_path(platform, *door))?;
        if written.is_some_and(|written| whole_seconds(written.modified) > whole_seconds(started)) {
            return Ok(true);
        }
    }
    Ok(false)
}

fn whole_seconds(time: SystemTime) -> u64 {
    time.duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct UnitReport {
    pub installed: bool,
    pub active: bool,
    pub main_pid: Option<u32>,
    pub since: Option<String>,
    pub unit_current: bool,
    pub binary_current: Option<bool>,
    pub binary_missing: Option<String>,
    pub current: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Report {
    #[serde(flatten)]
    pub teamd: UnitReport,
    pub watchdog_seconds: Option<u64>,
    pub door_discord: UnitReport,
}

fn unit_status(
    platform: &dyn Platform,
    spec: &ServiceSpec,
) -> Result<(UnitReport, ServiceStatus), Error> {
    let status = platform.service_status(&spec.name)?;
    let unit_current =
        status.installed && platform.service_matches(&with_installed_path(platform, spec)?)?;
    let binary_current = runs_installed(&spec.program, &status);
    let binary_missing = unbuilt(spec).map(|missing| missing.to_string());
    let report = UnitReport {
        installed: status.installed,
        active: status.active,
        main_pid: status.main_pid,
        since: status
            .since
            .and_then(|since| Timestamp::try_from(since).ok())
            .map(|since| format!("{since:.0}")),
        unit_current,
        binary_current,
        current: unit_current && binary_current != Some(false) && binary_missing.is_none(),
        binary_missing,
    };
    Ok((report, status))
}

pub fn status(
    platform: &dyn Platform,
    spec: &ServiceSpec,
    door: &ServiceSpec,
) -> Result<Report, Error> {
    let (teamd, status) = unit_status(platform, spec)?;
    let watchdog_seconds = (status.installed && platform.capabilities().service_watchdog)
        .then(|| status.watchdog.map_or(0, |limit| limit.as_secs()));
    let (door_discord, _) = unit_status(platform, door)?;
    Ok(Report {
        teamd,
        watchdog_seconds,
        door_discord,
    })
}

impl UnitReport {
    #[must_use]
    pub fn lines(&self, unit: Unit) -> Vec<String> {
        let program = unit.program();
        let installed = match (self.installed, &self.binary_missing) {
            (true, _) => "installed: yes",
            (false, Some(_)) => "installed: no",
            (false, None) => "installed: no (teamd service ensure installs it)",
        }
        .to_owned();
        let active = match (self.active, self.main_pid, &self.since) {
            (false, _, _) => "active: no".to_owned(),
            (true, Some(pid), Some(since)) => format!("active: yes, pid {pid} since {since}"),
            (true, Some(pid), None) => format!("active: yes, pid {pid}"),
            (true, None, _) => "active: yes".to_owned(),
        };
        let current = match &self.binary_missing {
            Some(missing) => format!("current: no, {missing}"),
            None if self.current => "current: yes".to_owned(),
            None if !self.installed => "current: no".to_owned(),
            None if !self.unit_current => {
                "current: no, its unit is not this checkout's, is newer than its process, is not the one systemd loaded or enabled, or, on macOS, is not the one launchd loaded (teamd service ensure rewrites it)"
                    .to_owned()
            }
            None => "current: no, its process does not run the unit's binary as it is now (teamd service ensure restarts it)"
                .to_owned(),
        };
        [installed, active, current]
            .into_iter()
            .map(|line| format!("{program} {line}"))
            .collect()
    }
}

impl Report {
    #[must_use]
    pub fn lines(&self) -> Vec<String> {
        let mut lines = self.teamd.lines(Unit::Teamd);
        if self.teamd.installed {
            lines.push(match self.watchdog_seconds {
                Some(0) => {
                    "teamd watchdog: none (teamd service ensure rewrites the unit)".to_owned()
                }
                Some(seconds) => {
                    format!("teamd watchdog: {seconds} s, systemd restarts a teamd that misses it")
                }
                None => format!(
                    "teamd watchdog: teamd's own stall guard, {} s (the service manager keeps none)",
                    watchdog::LIMIT.as_secs()
                ),
            });
        }
        lines.extend(self.door_discord.lines(Unit::DoorDiscord));
        lines
    }
}
