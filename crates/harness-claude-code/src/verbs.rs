use std::ffi::OsString;
use std::fs::{self, DirBuilder};
use std::io;
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

use serde_json::Value;
use team_harness::harness::{Harness, HarnessCapabilities, LaunchSpec, Launched, Permissions};
use team_harness::listing::{Activity, SessionListing};
use team_model::error::{Error, FileAction, Reason};
use team_platform::files::unavailable;
use team_platform::{Environment, Platform, ProcessSpec, Signal, Stdio};

use crate::{send, transcript};

const PROGRAM: &str = "claude";
const AFTER_TERMINATE: Duration = Duration::from_secs(2);
const MANY_VALUED: [&str; 2] = ["--tools", "--mcp-config"];

static CAPTURES: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Places {
    pub program: PathBuf,
    pub environment: Vec<(OsString, OsString)>,
    pub projects: PathBuf,
    pub sockets: PathBuf,
    pub fallback_sockets: PathBuf,
}

impl Places {
    #[must_use]
    pub fn of(environment: &Environment, uid: u32) -> Self {
        let socket_base = environment
            .runtime
            .clone()
            .filter(|runtime| !runtime.as_os_str().is_empty())
            .unwrap_or_else(|| environment.temp_dir());
        Self {
            program: PathBuf::from(PROGRAM),
            environment: Vec::new(),
            projects: environment.home.join(".claude").join("projects"),
            sockets: socket_base.join("cc-socks"),
            fallback_sockets: PathBuf::from(format!("/tmp/cc-socks-{uid}")),
        }
    }
}

pub struct ClaudeCode {
    platform: Box<dyn Platform>,
    places: Places,
}

struct Ran {
    command: String,
    status: ExitStatus,
    stdout: String,
    stderr: String,
}

impl Ran {
    fn succeeded(self) -> Result<Self, Error> {
        if self.status.success() {
            Ok(self)
        } else {
            Err(self.failure())
        }
    }

    fn failure(&self) -> Error {
        let ended = match (self.status.code(), self.status.signal()) {
            (Some(code), _) => format!("exit {code}"),
            (None, Some(signal)) => format!("signal {signal}"),
            (None, None) => "an unknown end".to_owned(),
        };
        let said = self
            .stderr
            .lines()
            .map(str::trim)
            .rfind(|line| !line.is_empty());
        command_failed(
            &self.command,
            match said {
                Some(line) => format!("{ended}: {line}"),
                None => ended,
            },
        )
    }
}

struct Capture {
    directory: PathBuf,
}

impl Capture {
    fn new(temp: &Path) -> Result<Self, Error> {
        fs::create_dir_all(temp)
            .map_err(|error| unavailable(FileAction::CreateDirectory, temp, &error))?;
        loop {
            let number = CAPTURES.fetch_add(1, Ordering::Relaxed);
            let directory = temp.join(format!("claude-{}-{number}", std::process::id()));
            match DirBuilder::new().mode(0o700).create(&directory) {
                Ok(()) => return Ok(Self { directory }),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => {
                    return Err(unavailable(FileAction::CreateDirectory, &directory, &error));
                }
            }
        }
    }

    fn file(&self, name: &str) -> PathBuf {
        self.directory.join(name)
    }

    fn read(&self, name: &str) -> Result<String, Error> {
        let path = self.file(name);
        match fs::read(&path) {
            Ok(bytes) => Ok(String::from_utf8_lossy(&bytes).into_owned()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(String::new()),
            Err(error) => Err(unavailable(FileAction::Read, &path, &error)),
        }
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.directory);
    }
}

fn command_failed(command: &str, cause: String) -> Error {
    Error::unavailable(Reason::SessionCommandFailed {
        command: command.to_owned(),
        cause,
    })
}

pub fn launch_words(spec: &LaunchSpec) -> Result<Vec<String>, Error> {
    let mut words = vec!["--bg".to_owned()];
    let flag = |words: &mut Vec<String>, name: &str| words.push(name.to_owned());
    let valued = |words: &mut Vec<String>, name: &str, value: Option<&str>| {
        if let Some(value) = value {
            words.push(name.to_owned());
            words.push(value.to_owned());
        }
    };
    if spec.restricted {
        flag(&mut words, "--restricted");
    }
    valued(&mut words, "--tools", spec.tools.as_deref());
    if spec.mcp_only {
        flag(&mut words, "--strict-mcp-config");
    }
    valued(&mut words, "--mcp-config", spec.mcp_config.as_deref());
    valued(&mut words, "--name", spec.name.as_deref());
    valued(&mut words, "--model", spec.model.as_deref());
    valued(&mut words, "--effort", spec.effort.as_deref());
    valued(
        &mut words,
        "--autocompact",
        spec.compact_at.map(|at| at.to_string()).as_deref(),
    );
    valued(&mut words, "--settings", spec.settings.as_deref());
    if spec.user_settings_only {
        valued(&mut words, "--setting-sources", Some("user"));
    }
    for directory in &spec.toolkit_dirs {
        valued(
            &mut words,
            "--plugin-dir",
            Some(&directory.to_string_lossy()),
        );
    }
    valued(
        &mut words,
        "--append-system-prompt-file",
        spec.system_prompt_file
            .as_ref()
            .map(|file| file.to_string_lossy())
            .as_deref(),
    );
    match spec.permissions {
        Some(Permissions::Auto) => valued(&mut words, "--permission-mode", Some("auto")),
        Some(Permissions::Bypass) => flag(&mut words, "--dangerously-skip-permissions"),
        None => {}
    }
    valued(&mut words, "--channels", spec.channel.as_deref());
    if let Some(prompt) = &spec.prompt {
        let last_option = words.iter().rev().nth(1).map(String::as_str);
        if last_option.is_some_and(|option| MANY_VALUED.contains(&option)) {
            return Err(Error::refused(Reason::PromptAfterManyValuedOption));
        }
        words.push(prompt.clone());
    }
    Ok(words)
}

impl ClaudeCode {
    #[must_use]
    pub fn new(platform: Box<dyn Platform>, places: Places) -> Self {
        Self { platform, places }
    }

    #[must_use]
    pub fn places(&self) -> &Places {
        &self.places
    }

    fn run(
        &self,
        command: String,
        words: Vec<String>,
        directory: Option<&Path>,
        limit: Option<Duration>,
    ) -> Result<Ran, Error> {
        let capture = Capture::new(&self.platform.temp_dir())?;
        let mut spec = ProcessSpec::new(&self.places.program).args(words);
        spec.directory = directory.map(Path::to_path_buf);
        spec.environment.clone_from(&self.places.environment);
        spec.stdout = Stdio::File(capture.file("out"));
        spec.stderr = Stdio::File(capture.file("err"));
        let mut child = self.platform.spawn(&spec)?;
        let status = match limit {
            None => self.platform.reap(child)?,
            Some(limit) => match self.platform.wait(&mut child, limit)? {
                Some(status) => status,
                None => {
                    self.platform.signal(&child, Signal::Terminate)?;
                    if self.platform.wait(&mut child, AFTER_TERMINATE)?.is_none() {
                        self.platform.signal(&child, Signal::Kill)?;
                    }
                    self.platform.reap(child)?;
                    return Err(command_failed(
                        &command,
                        format!("it did not end within {limit:?}"),
                    ));
                }
            },
        };
        Ok(Ran {
            command,
            status,
            stdout: capture.read("out")?,
            stderr: capture.read("err")?,
        })
    }

    fn verb(&self, verb: &str, id: &str, limit: Option<Duration>) -> Result<Ran, Error> {
        self.run(
            format!("{PROGRAM} {verb} {id}"),
            vec![verb.to_owned(), id.to_owned()],
            None,
            limit,
        )?
        .succeeded()
    }
}

impl Harness for ClaudeCode {
    fn launch(&self, spec: &LaunchSpec, limit: Option<Duration>) -> Result<Launched, Error> {
        if let Some(directory) = spec
            .directory
            .as_ref()
            .filter(|directory| !directory.is_dir())
        {
            return Err(Error::refused(Reason::LaunchDirectoryMissing(
                directory.clone(),
            )));
        }
        let words = launch_words(spec)?;
        let ran = self.run(
            format!("{PROGRAM} --bg"),
            words,
            spec.directory.as_deref(),
            limit,
        )?;
        let launched = Launched::read(&format!("{}{}", ran.stdout, ran.stderr));
        if ran.status.success() || launched.untrusted {
            Ok(launched)
        } else {
            Err(ran.failure())
        }
    }

    fn list(&self, all: bool, limit: Option<Duration>) -> Result<Vec<SessionListing>, Error> {
        let mut words = vec!["agents".to_owned(), "--json".to_owned()];
        if all {
            words.push("--all".to_owned());
        }
        let command = format!("{PROGRAM} {}", words.join(" "));
        let ran = self.run(command.clone(), words, None, limit)?.succeeded()?;
        let from = format!("from {command}");
        let value: Value = serde_json::from_str(&ran.stdout).map_err(|error| {
            Error::unavailable(Reason::SessionListNotJson {
                from: from.clone(),
                cause: error.to_string(),
            })
        })?;
        let Value::Array(sessions) = value else {
            return Err(Error::unavailable(Reason::SessionListNotArray(from)));
        };
        Ok(sessions
            .iter()
            .filter_map(SessionListing::from_value)
            .collect())
    }

    fn stop(&self, id: &str, limit: Option<Duration>) -> Result<(), Error> {
        self.verb("stop", id, limit).map(|_| ())
    }

    fn remove(&self, id: &str, limit: Option<Duration>) -> Result<(), Error> {
        self.verb("rm", id, limit).map(|_| ())
    }

    fn logs(&self, id: &str, limit: Option<Duration>) -> Result<String, Error> {
        self.verb("logs", id, limit).map(|ran| ran.stdout)
    }

    fn send(&self, id: &str, text: &str, limit: Option<Duration>) -> Result<(), Error> {
        let sessions = self.list(true, limit)?;
        let session = sessions
            .iter()
            .find(|session| session.id.as_deref() == Some(id))
            .ok_or_else(|| Error::refused(Reason::NoSuchSession(id.to_owned())))?;
        let pid = session
            .pid
            .ok_or_else(|| Error::unavailable(Reason::NoLiveProcess(session.named().to_owned())))?;
        send::deliver(&send::socket(&self.places, pid), text, limit)
    }

    fn read_transcript(
        &self,
        session: &SessionListing,
        parse_after: Duration,
        _limit: Option<Duration>,
    ) -> Result<Option<Activity>, Error> {
        transcript::activity(
            &self.places.projects,
            session,
            parse_after,
            SystemTime::now(),
        )
    }

    fn capabilities(&self) -> HarnessCapabilities {
        HarnessCapabilities {
            permission_answered_from_outside: false,
            compaction_can_be_held: true,
            pre_tool_hook_covers_every_tool: true,
            session_is_its_own_process: true,
            text_to_idle_session: true,
        }
    }
}
