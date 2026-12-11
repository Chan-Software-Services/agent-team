use std::ffi::OsString;
use std::fmt::Display;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_fetch::failure::Failure;
use team_fetch::link::Host;
use team_fetch::text::Line;

use crate::hosts::Reach;
use crate::proxy::{Reason, Traffic};

const TERMINATED: i32 = 143;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadOnly {
    pub from: PathBuf,
    pub to: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stage {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub read_only: Vec<ReadOnly>,
    pub network: Option<Reach>,
    pub limit: Duration,
    pub input: Vec<u8>,
}

impl Stage {
    #[must_use]
    pub fn new(program: impl Into<PathBuf>, limit: Duration) -> Self {
        Self {
            program: program.into(),
            args: Vec::new(),
            read_only: Vec::new(),
            network: None,
            limit,
            input: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ending {
    Exited(i32),
    OverTime,
    OverBytes,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ran {
    pub ending: Ending,
    pub output: Vec<u8>,
    pub errors: Vec<u8>,
    pub traffic: Traffic,
}

impl Ran {
    pub fn unless_private(self) -> Result<Self, Failure> {
        let private = self
            .traffic
            .refusals
            .iter()
            .filter(|refusal| refusal.reason == Reason::PrivateAddress)
            .find_map(|refusal| refusal.host.clone());
        match private {
            Some(host) => Err(Failure::PrivateAddress { host }),
            None => Ok(self),
        }
    }

    pub fn ended_well(
        &self,
        stage: &Stage,
        host: &Host,
        tool: &'static str,
    ) -> Result<(), Failure> {
        let code = match self.ending {
            Ending::Exited(0) => return Ok(()),
            Ending::OverTime => {
                return Err(Failure::TookTooLong {
                    host: host.clone(),
                    seconds: stage.limit.as_secs(),
                });
            }
            Ending::Exited(code) => code,
            Ending::OverBytes => TERMINATED,
        };
        Err(Failure::NoUsableAnswer {
            host: host.clone(),
            tool,
            code,
        })
    }
}

pub trait Runner {
    fn ready(&self) -> Result<(), Failure>;
    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure>;
}

pub(crate) struct Runs<'a> {
    runner: &'a dyn Runner,
    pub(crate) work: &'a Path,
    pub(crate) hosts: Vec<Host>,
}

impl<'a> Runs<'a> {
    pub(crate) fn new(runner: &'a dyn Runner, work: &'a Path) -> Self {
        Self {
            runner,
            work,
            hosts: Vec::new(),
        }
    }

    pub(crate) fn having_asked(self, hosts: Vec<Host>) -> Self {
        Self { hosts, ..self }
    }

    pub(crate) fn run(&mut self, stage: &Stage) -> Result<Ran, Failure> {
        let ran = self.runner.run(stage, self.work)?;
        for host in &ran.traffic.hosts {
            if !self.hosts.contains(host) {
                self.hosts.push(host.clone());
            }
        }
        Ok(ran)
    }
}

pub(crate) fn local_error(reason: impl Display) -> Failure {
    Failure::LocalError {
        line: Line::read(&reason.to_string()),
    }
}

pub(crate) fn not_started(reason: impl Display) -> Failure {
    Failure::SandboxNotStarted {
        line: Line::read(&reason.to_string()),
    }
}
