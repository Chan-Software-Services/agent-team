use std::any::Any;
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::panic::{self, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use harness_claude_code::hook::{self, HookEvent};
use serde::de::DeserializeOwned;
use team_guard::{CANNOT, Guard, Outcome, ReaderFailure, Records, World};
use team_model::error::Error;
use team_model::lease::{FENCE, Fenced, OFFLINE, Offline, PROBE, RECORD, Reading, Role, Time};
use team_platform::{Platform, ProcessSpec, Stdio};

use crate::lease::{modified, now};

pub(crate) mod lead;

#[cfg(panic = "abort")]
compile_error!("team guard must catch a panic and refuse the call: build with panic = \"unwind\"");

pub(crate) const CLASSES_LIMIT: Duration = Duration::from_secs(45);
const READER: &str = "fence_rules.py";
const END_LINE: &str = "end\n";

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(crate) struct Settings {
    pub(crate) lib: Option<PathBuf>,
    pub(crate) report: Option<PathBuf>,
}

impl Settings {
    pub(crate) fn from_process() -> Self {
        let named = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty());
        Self {
            lib: named("TEAM_LIB").map(PathBuf::from),
            report: named("TEAM_GUARD_REPORT").map(PathBuf::from),
        }
    }
}

struct Host<'a> {
    platform: &'a dyn Platform,
    settings: &'a Settings,
}

pub(crate) fn named(arguments: &[OsString]) -> Option<Guard> {
    if arguments.get(1)? != "guard" {
        return None;
    }
    match arguments.get(2)?.to_str()? {
        "fence" => Some(Guard::Fence),
        "lead" => Some(Guard::Lead),
        _ => None,
    }
}

pub(crate) fn held(
    guard: Guard,
    settings: &Settings,
    stdin: &mut dyn Read,
    stderr: &mut dyn Write,
    call: impl FnOnce(&mut dyn Read, &mut dyn Write) -> u8,
) -> u8 {
    let mut heard = Heard {
        stdin,
        input: Vec::new(),
    };
    let code = panic::catch_unwind(AssertUnwindSafe(|| call(&mut heard, &mut *stderr)))
        .unwrap_or_else(|panic| {
            let why = format!(
                "{} stopped on a bug ({}); {CANNOT}",
                guard.name(),
                panic_message(panic.as_ref())
            );
            finish(&Outcome::unable(guard, &why), settings, stderr)
        });
    match guard {
        Guard::Lead if code != 0 && heard.a_helper_stops() => lead::STOP_ANYWAY,
        Guard::Lead | Guard::Fence => code,
    }
}

struct Heard<'a> {
    stdin: &'a mut dyn Read,
    input: Vec<u8>,
}

impl Read for Heard<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let count = self.stdin.read(buffer)?;
        self.input.extend(buffer.iter().take(count));
        Ok(count)
    }
}

impl Heard<'_> {
    fn a_helper_stops(&mut self) -> bool {
        let _ignored = panic::catch_unwind(AssertUnwindSafe(|| self.read_to_end(&mut Vec::new())));
        matches!(hook::event(&self.input), Some(HookEvent::SubagentStop(_)))
    }
}

fn panic_message(panic: &(dyn Any + Send)) -> &str {
    panic
        .downcast_ref::<&str>()
        .copied()
        .or_else(|| panic.downcast_ref::<String>().map(String::as_str))
        .and_then(|message| message.lines().next())
        .filter(|line| !line.is_empty())
        .unwrap_or("no message")
}

pub(crate) fn refuse_arguments(guard: Guard, settings: &Settings, stderr: &mut dyn Write) -> u8 {
    finish(&Outcome::arguments_refused(guard), settings, stderr)
}

fn cannot_start(guard: Guard, error: &Error, settings: &Settings, stderr: &mut dyn Write) -> u8 {
    let why = format!("{} cannot start ({error}); {CANNOT}", guard.name());
    finish(&Outcome::unable(guard, &why), settings, stderr)
}

pub(crate) fn fence(
    role: Role,
    platform: Result<Box<dyn Platform>, Error>,
    settings: &Settings,
    stdin: &mut dyn Read,
    stderr: &mut dyn Write,
) -> u8 {
    let platform = match platform {
        Ok(platform) => platform,
        Err(error) => return cannot_start(Guard::Fence, &error, settings, stderr),
    };
    let mut input = Vec::new();
    if stdin.read_to_end(&mut input).is_err() {
        input.clear();
    }
    let mut host = Host {
        platform: platform.as_ref(),
        settings,
    };
    let outcome = team_guard::fence(role, &input, &mut host);
    finish(&outcome, settings, stderr)
}

fn finish(outcome: &Outcome, settings: &Settings, stderr: &mut dyn Write) -> u8 {
    let _ignored = stderr.write_all(outcome.stderr().as_bytes());
    if let (Some(report), Some(line)) = (&settings.report, outcome.report_line()) {
        let _ignored = OpenOptions::new()
            .append(true)
            .create(true)
            .open(report)
            .and_then(|mut file| file.write_all(line.as_bytes()));
    }
    outcome.exit_code()
}

impl World for Host<'_> {
    fn classes(&mut self, input: &[u8]) -> Result<String, ReaderFailure> {
        let failed = |why: String| ReaderFailure::Failed(why);
        let Some(lib) = &self.settings.lib else {
            return Err(failed(format!(
                "TEAM_LIB names no directory to find {READER} in"
            )));
        };
        let staged = Staged::write(&self.platform.temp_dir(), input)
            .map_err(|error| failed(format!("cannot stage the hook's input: {error}")))?;
        let mut spec = ProcessSpec::new("python3")
            .args([OsString::from("-I"), lib.join(READER).into_os_string()]);
        spec.stdin = Stdio::File(staged.path.clone());
        spec.stdout = Stdio::Capture;
        spec.stderr = Stdio::Capture;
        let child = self
            .platform
            .spawn(&spec)
            .map_err(|error| failed(error.to_string()))?;
        let finished = self
            .platform
            .finish(child, Some(CLASSES_LIMIT))
            .map_err(|error| failed(error.to_string()))?;
        drop(staged);
        match finished.status {
            None => Err(ReaderFailure::TimedOut(format!(
                "{READER} gave no answer within {} seconds",
                CLASSES_LIMIT.as_secs()
            ))),
            Some(status) if status.success() => {
                answer_without_its_end(&finished.stdout).map_err(failed)
            }
            Some(status) => Err(failed(
                last_line(&finished.stderr)
                    .or_else(|| last_line(&finished.stdout))
                    .map_or_else(|| format!("{READER} exited {status}"), str::to_owned),
            )),
        }
    }

    fn records(&mut self) -> Records {
        let platform = self.platform;
        let directory = platform.state_dir();
        let now = now();
        let stamped = |name: &str| -> Option<(Vec<u8>, Time)> {
            let path = directory.join(name);
            match platform.read(&path) {
                Ok(None) => None,
                Ok(Some(bytes)) => Some((bytes, modified(&path).unwrap_or(now))),
                Err(_) => Some((Vec::new(), modified(&path).unwrap_or(now))),
            }
        };
        Records {
            machine: platform.machine().ok(),
            homeless: homeless(platform),
            fenced: stamped(FENCE).map(|(bytes, mtime)| Fenced::read(&bytes, mtime)),
            offline: stamped(OFFLINE).map(|(bytes, mtime)| Offline::read(&bytes, mtime)),
            record: reading(platform, &directory.join(RECORD)),
            probe: reading(platform, &directory.join(PROBE)),
            state_dir: directory,
            now,
            zone: crate::zone::shown(platform),
        }
    }
}

fn answer_without_its_end(stdout: &str) -> Result<String, String> {
    stdout
        .strip_suffix(END_LINE)
        .filter(|rest| rest.is_empty() || rest.ends_with('\n'))
        .map(str::to_owned)
        .ok_or_else(|| format!("{READER} ended its answer without its end line"))
}

fn reading<T: DeserializeOwned>(platform: &dyn Platform, path: &Path) -> Reading<T> {
    match platform.read(path) {
        Ok(bytes) => Reading::of(bytes.as_deref()),
        Err(_) => Reading::Unreadable,
    }
}

fn homeless(platform: &dyn Platform) -> Option<String> {
    platform.team_home().err().map(|error| error.to_string())
}

fn last_line(text: &str) -> Option<&str> {
    text.lines().rev().find(|line| !line.trim().is_empty())
}

struct Staged {
    path: PathBuf,
}

impl Staged {
    fn write(directory: &Path, input: &[u8]) -> std::io::Result<Self> {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |since| since.as_nanos());
        let path = directory.join(format!(
            "team-guard-fence.{}.{stamp}.json",
            std::process::id()
        ));
        let mut file: File = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)?;
        let staged = Self { path };
        file.write_all(input)?;
        Ok(staged)
    }
}

impl Drop for Staged {
    fn drop(&mut self) {
        let _ignored = fs::remove_file(&self.path);
    }
}

#[cfg(test)]
mod tests;
