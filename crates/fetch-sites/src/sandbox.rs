use std::env::{self, consts};
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

use team_fetch::failure::Failure;
use team_model::error::Error;
use team_platform::{Child, Platform, ProcessSpec, Stdio};

use crate::inside::{self, SOCKET, code};
use crate::proxy::{Proxy, WayOut};
use crate::scratch::{self, Scratch};
use crate::stage::{Ending, Ran, Runner, Stage, local_error, not_started};

pub const WORK: &str = "/work";
pub const MOST_OUTPUT: u64 = 32 * 1024 * 1024;

pub(crate) const BUBBLEWRAP: &str = "bwrap";
pub(crate) const BASH: &str = "bash";
const WITHOUT_DESCRIPTORS: &str =
    r#"for fd in /proc/self/fd/*; do fd=${fd##*/}; ((fd > 2)) && exec {fd}>&- ; done; exec "$@""#;
pub const INSIDE: &str = "/inside/fetch";
const HOST_NAME: &str = "fetch";
const LINKS: [&str; 6] = ["/bin", "/sbin", "/lib", "/lib64", "/lib32", "/libx32"];
const SETTINGS: [&str; 3] = ["/etc/ssl", "/etc/ca-certificates", "/etc/fonts"];
const ENVIRONMENT: [[&str; 2]; 3] = [
    ["HOME", "/tmp"],
    ["PATH", "/usr/bin"],
    ["LC_ALL", "C.UTF-8"],
];
const MOST_TEMPORARY: &str = "1073741824";
const MOST_SHARED: &str = "268435456";
const START_LIMIT: Duration = Duration::from_secs(10);
const SLICE: Duration = Duration::from_millis(50);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Inside {
    pub program: PathBuf,
    pub args: Vec<OsString>,
}

impl Inside {
    #[must_use]
    pub fn program(program: impl Into<PathBuf>) -> Self {
        Self {
            program: program.into(),
            args: Vec::new(),
        }
    }
}

pub struct Sandbox<'a> {
    platform: &'a dyn Platform,
    inside: Inside,
    way_out: WayOut,
    os: &'static str,
    ready: OnceLock<Result<(), Failure>>,
}

impl<'a> Sandbox<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, inside: Inside) -> Self {
        Self {
            platform,
            inside,
            way_out: WayOut::default(),
            os: consts::OS,
            ready: OnceLock::new(),
        }
    }

    #[must_use]
    pub fn on(mut self, os: &'static str) -> Self {
        self.os = os;
        self
    }

    #[must_use]
    pub fn through(mut self, way_out: WayOut) -> Self {
        self.way_out = way_out;
        self
    }

    fn start_once(&self) -> Result<(), Failure> {
        if self.os != "linux" {
            return Err(Failure::NoSandboxHere { os: self.os });
        }
        scratch::sweep(&self.platform.temp_dir());
        let work = self.scratch()?;
        let ran = self.start(&Stage::new("/usr/bin/true", START_LIMIT), work.path())?;
        match ran.ending {
            Ending::Exited(0) => Ok(()),
            Ending::Exited(_) | Ending::OverBytes => Err(not_started(
                String::from_utf8_lossy(&ran.errors)
                    .lines()
                    .find(|line| !line.trim().is_empty())
                    .unwrap_or_default(),
            )),
            Ending::OverTime => Err(not_started("bubblewrap did not start in time")),
        }
    }

    fn start(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        let bubblewrap = self.found(BUBBLEWRAP, "bubblewrap (bwrap) is not on PATH")?;
        let bash = self.found(BASH, "bash is not on PATH")?;
        let scratch = self.scratch()?;
        let at = |name: &str| scratch.path().join(name);
        let proxy = stage
            .network
            .map(|reach| Proxy::start(&at("way-out"), reach, &self.way_out))
            .transpose()
            .map_err(local_error)?;
        let stdin = if stage.input.is_empty() {
            Stdio::Null
        } else {
            fs::write(at("input"), &stage.input).map_err(local_error)?;
            Stdio::File(at("input"))
        };
        let spec = ProcessSpec {
            unset_environment: env::vars_os().map(|(name, _)| name).collect(),
            stdin,
            stdout: Stdio::File(at("output")),
            stderr: Stdio::File(at("errors")),
            ..ProcessSpec::new(bash).args(
                ["-c", WITHOUT_DESCRIPTORS, BASH]
                    .map(OsString::from)
                    .into_iter()
                    .chain([bubblewrap.into_os_string()])
                    .chain(self.arguments(stage, work, proxy.as_ref().map(|_| at("way-out")))),
            )
        };
        let child = self.platform.spawn(&spec).map_err(not_started)?;
        let ending = self
            .watch(child, stage.limit, proxy.as_ref())
            .map_err(local_error)?;
        let read = |name| read_back(&at(name)).map_err(local_error);
        Ok(Ran {
            ending,
            output: read("output")?,
            errors: read("errors")?,
            traffic: proxy.as_ref().map(Proxy::traffic).unwrap_or_default(),
        })
    }

    fn arguments(&self, stage: &Stage, work: &Path, way_out: Option<PathBuf>) -> Vec<OsString> {
        let mut line = Arguments::default();
        line.add(["--unshare-all", "--unshare-user", "--disable-userns"]);
        line.add(["--cap-drop", "ALL", "--die-with-parent", "--new-session"]);
        line.add(["--hostname", HOST_NAME, "--clearenv"]);
        for [name, value] in ENVIRONMENT {
            line.add(["--setenv", name, value]);
        }
        line.add(["--ro-bind", "/usr", "/usr"]);
        for link in LINKS {
            match fs::read_link(link) {
                Ok(target) => line.mount("--symlink", target, link),
                Err(_) => line.mount("--ro-bind-try", link, link),
            }
        }
        for settings in SETTINGS {
            line.mount("--ro-bind-try", settings, settings);
        }
        line.add(["--proc", "/proc", "--dev", "/dev"]);
        line.add(["--size", MOST_SHARED, "--tmpfs", "/dev/shm"]);
        line.add(["--size", MOST_TEMPORARY, "--tmpfs", "/tmp"]);
        line.mount("--ro-bind", &self.inside.program, INSIDE);
        if let Some(way_out) = way_out {
            line.mount("--ro-bind", way_out, SOCKET);
        }
        for one in &stage.read_only {
            line.mount("--ro-bind", &one.from, &one.to);
        }
        line.mount("--bind", work, WORK);
        line.add(["--remount-ro", "/dev", "--remount-ro", "/"]);
        line.add(["--chdir", WORK, "--", INSIDE]);
        line.0.extend(self.inside.args.iter().cloned());
        line.0.extend(inside::arguments(
            stage.network.is_some(),
            &stage.program,
            &stage.args,
        ));
        line.0
    }

    fn watch(
        &self,
        mut child: Child,
        limit: Duration,
        proxy: Option<&Proxy>,
    ) -> Result<Ending, Error> {
        let deadline = Instant::now() + limit;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            let status = self.platform.wait(&mut child, left.min(SLICE))?;
            if proxy.is_some_and(Proxy::is_over_bytes) {
                self.platform.finish(child, Some(Duration::ZERO))?;
                return Ok(Ending::OverBytes);
            }
            if let Some(status) = status {
                return Ok(Ending::Exited(code(status)));
            }
            if left.is_zero() {
                let finished = self.platform.finish(child, Some(Duration::ZERO))?;
                return Ok(finished
                    .status
                    .map_or(Ending::OverTime, |status| Ending::Exited(code(status))));
            }
        }
    }

    fn found(&self, program: &str, missing: &str) -> Result<PathBuf, Failure> {
        self.platform
            .find_program(program)
            .ok_or_else(|| not_started(missing))
    }

    fn scratch(&self) -> Result<Scratch, Failure> {
        Scratch::within(&self.platform.temp_dir()).map_err(local_error)
    }
}

impl Runner for Sandbox<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.ready.get_or_init(|| self.start_once()).clone()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        self.ready()?;
        self.start(stage, work)?.unless_private()
    }
}

#[derive(Default)]
struct Arguments(Vec<OsString>);

impl Arguments {
    fn add<const COUNT: usize>(&mut self, words: [&str; COUNT]) {
        self.0.extend(words.map(OsString::from));
    }

    fn mount(&mut self, how: &str, from: impl Into<OsString>, to: impl Into<OsString>) {
        self.0.extend([how.into(), from.into(), to.into()]);
    }
}

fn read_back(path: &Path) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)?
        .take(MOST_OUTPUT)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}
