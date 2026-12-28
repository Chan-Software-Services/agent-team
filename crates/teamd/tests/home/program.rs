use std::fs;
use std::io::Read as _;
use std::path::PathBuf;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use team_api::client::{Client, Events};

use super::{Home, program_environment};

pub const START_WAIT: Duration = Duration::from_secs(20);
pub const END_WAIT: Duration = Duration::from_secs(20);

const QUIET_FLAGS: [&str; 5] = [
    "--no-lease-watch",
    "--no-inbox",
    "--no-heartbeat",
    "--idle-exit",
    "60",
];

pub struct Program<'home> {
    home: &'home Home,
}

impl Home {
    pub fn program(&self) -> Program<'_> {
        assert!(
            self.set_clock().is_none(),
            "teamd's program has only the machine's clock, and this home's was set"
        );
        Program { home: self }
    }
}

impl Program<'_> {
    pub fn command(&self, arguments: &[&str]) -> Command {
        let Some(teamd) = option_env!("CARGO_BIN_EXE_teamd") else {
            panic!("teamd's program belongs to teamd's own tests");
        };
        let root = self.home.root();
        let bin = self.home.bin();
        let mut path = bin.clone().into_os_string();
        if let Some(inherited) = std::env::var_os("PATH") {
            path.push(":");
            path.push(inherited);
        }
        let mut command = Command::new(teamd);
        command
            .args(arguments)
            .env_clear()
            .env("HOME", root.join("home"))
            .env("TEAM_HOME", self.home.records())
            .env("XDG_RUNTIME_DIR", root.join("run"))
            .env("TMPDIR", root.join("tmp"))
            .env("TEAM_PATH_FIRST", bin)
            .env("PATH", path)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Some(cli) = std::env::var_os("TEAM_CLI") {
            command.env("TEAM_CLI", cli);
        }
        command
    }

    pub fn runtime(&self) -> PathBuf {
        program_environment(self.home.root()).runtime_dir()
    }

    pub fn client(&self) -> Client {
        Client::connect(&self.runtime(), &self.home.records()).expect("teamd answers")
    }

    pub fn door(&self) -> (Client, Events) {
        super::door(
            self.home.platform().as_ref(),
            &self.runtime(),
            &self.home.records(),
        )
    }

    pub fn serve(&self) -> Service {
        self.serve_with(&QUIET_FLAGS)
    }

    pub fn serve_with(&self, flags: &[&str]) -> Service {
        let arguments: Vec<&str> = std::iter::once("serve")
            .chain(flags.iter().copied())
            .collect();
        let child = self.command(&arguments).spawn().expect("teamd starts");
        let mut service = Service(Some(child));
        let deadline = Instant::now() + START_WAIT;
        while Client::connect(&self.runtime(), &self.home.records()).is_err() {
            if service.ended().is_some() {
                panic!("teamd serve ended: {}", service.stderr());
            }
            assert!(Instant::now() < deadline, "teamd serve did not answer");
            thread::sleep(Duration::from_millis(20));
        }
        service
    }

    pub fn log(&self) -> String {
        let directory = self.home.state().join("teamd");
        let mut files: Vec<PathBuf> = fs::read_dir(&directory)
            .expect("the log directory")
            .map(|entry| entry.expect("a log file").path())
            .collect();
        files.sort();
        files
            .iter()
            .map(|file| fs::read_to_string(file).expect("the log"))
            .collect()
    }
}

pub struct Service(Option<Child>);

impl Service {
    pub fn child(&mut self) -> &mut Child {
        self.0.as_mut().expect("teamd serve runs")
    }

    pub fn signal(&mut self, name: &str) {
        let id = self.child().id().to_string();
        let sent = Command::new("kill")
            .args([&format!("-{name}"), &id])
            .status()
            .expect("kill runs");
        assert!(sent.success(), "teamd serve takes {name}");
    }

    pub fn ended(&mut self) -> Option<ExitStatus> {
        self.child().try_wait().expect("teamd serve is read")
    }

    pub fn wait(&mut self, limit: Duration) -> ExitStatus {
        let deadline = Instant::now() + limit;
        loop {
            if let Some(status) = self.ended() {
                return status;
            }
            assert!(
                Instant::now() < deadline,
                "teamd serve did not end within {limit:?}: {}",
                self.stderr()
            );
            thread::sleep(Duration::from_millis(20));
        }
    }

    pub fn stderr(&mut self) -> String {
        if self.ended().is_none() {
            return "(still running)".to_owned();
        }
        let mut text = String::new();
        if let Some(stderr) = self.child().stderr.as_mut() {
            stderr.read_to_string(&mut text).expect("teamd's stderr");
        }
        text
    }

    pub fn stop(mut self) -> ExitStatus {
        self.signal("TERM");
        self.wait(END_WAIT)
    }

    pub fn kill(&mut self) {
        if let Some(mut child) = self.0.take() {
            let _killed = child.kill();
            let _reaped = child.wait();
        }
    }
}

impl Drop for Service {
    fn drop(&mut self) {
        self.kill();
    }
}
