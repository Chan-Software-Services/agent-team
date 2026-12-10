use std::collections::VecDeque;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use team_fetch::failure::Failure;
use team_fetch::link::Host;

use crate::proxy::{Reason, Refusal, Traffic};
use crate::stage::{Ending, Ran, Runner, Stage, not_started};

#[derive(Debug, Clone)]
pub struct Recorded {
    ran: Ran,
    files: Vec<(PathBuf, Vec<u8>)>,
}

impl Recorded {
    #[must_use]
    pub fn printing(output: impl Into<Vec<u8>>) -> Self {
        Self {
            ran: Ran {
                ending: Ending::Exited(0),
                output: output.into(),
                errors: Vec::new(),
                traffic: Traffic::default(),
            },
            files: Vec::new(),
        }
    }

    #[must_use]
    pub fn exiting(self, code: i32) -> Self {
        self.ending(Ending::Exited(code))
    }

    #[must_use]
    pub fn ending(mut self, ending: Ending) -> Self {
        self.ran.ending = ending;
        self
    }

    #[must_use]
    pub fn saying(mut self, errors: impl Into<Vec<u8>>) -> Self {
        self.ran.errors = errors.into();
        self
    }

    #[must_use]
    pub fn leaving(mut self, name: impl Into<PathBuf>, bytes: impl Into<Vec<u8>>) -> Self {
        self.files.push((name.into(), bytes.into()));
        self
    }

    #[must_use]
    pub fn reaching(mut self, host: &str) -> Self {
        self.ran.traffic.hosts.extend(Host::parse(host));
        self
    }

    #[must_use]
    pub fn refusing(mut self, host: &str) -> Self {
        let (Ok(host) | Err(Failure::PrivateAddress { host })) = Host::parse(host) else {
            return self;
        };
        self.ran.traffic.refusals.push(Refusal {
            host: Some(host),
            reason: Reason::PrivateAddress,
        });
        self
    }
}

#[derive(Debug)]
pub struct FakeRunner {
    unavailable: Option<Failure>,
    answers: Mutex<VecDeque<Recorded>>,
    stages: Mutex<Vec<Stage>>,
}

impl FakeRunner {
    #[must_use]
    pub fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self {
            unavailable: None,
            answers: Mutex::new(answers.into_iter().collect()),
            stages: Mutex::default(),
        }
    }

    #[must_use]
    pub fn unavailable(failure: Failure) -> Self {
        Self {
            unavailable: Some(failure),
            ..Self::new([])
        }
    }

    #[must_use]
    pub fn stages(&self) -> Vec<Stage> {
        self.stages
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

impl Runner for FakeRunner {
    fn ready(&self) -> Result<(), Failure> {
        self.unavailable.clone().map_or(Ok(()), Err)
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        self.ready()?;
        self.stages
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(stage.clone());
        let recorded = self
            .answers
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .pop_front()
            .ok_or_else(|| not_started("the fake runner has no recorded answer left"))?;
        for (name, bytes) in recorded.files {
            fs::write(work.join(name), bytes).map_err(not_started)?;
        }
        recorded.ran.unless_private()
    }
}
