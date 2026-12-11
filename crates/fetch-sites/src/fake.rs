use std::collections::VecDeque;
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use team_fetch::failure::Failure;
use team_fetch::link::Host;

use crate::install::Download;
use crate::proxy::{Reason, Refusal, Traffic};
use crate::stage::{Ending, Ran, Runner, Stage, not_started};

#[derive(Debug, Clone)]
pub struct Recorded {
    ran: Ran,
    files: Vec<(PathBuf, Left)>,
}

#[derive(Debug, Clone)]
enum Left {
    Bytes(Vec<u8>),
    Length(u64),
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
        self.files.push((name.into(), Left::Bytes(bytes.into())));
        self
    }

    #[must_use]
    pub fn leaving_length(mut self, name: impl Into<PathBuf>, length: u64) -> Self {
        self.files.push((name.into(), Left::Length(length)));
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
        for (name, left) in recorded.files {
            let path = work.join(name);
            match left {
                Left::Bytes(bytes) => fs::write(path, bytes),
                Left::Length(length) => File::create(path).and_then(|file| file.set_len(length)),
            }
            .map_err(not_started)?;
        }
        recorded.ran.unless_private()
    }
}

#[derive(Debug)]
pub struct FakeDownload {
    served: Vec<(String, Vec<u8>)>,
    asked: Mutex<Vec<String>>,
}

impl FakeDownload {
    #[must_use]
    pub fn new<'a>(served: impl IntoIterator<Item = (&'a str, &'a [u8])>) -> Self {
        Self {
            served: served
                .into_iter()
                .map(|(address, bytes)| (address.to_owned(), bytes.to_vec()))
                .collect(),
            asked: Mutex::default(),
        }
    }

    #[must_use]
    pub fn cut_short(self, address: &str, length: usize) -> Self {
        self.altered(address, |bytes| bytes.truncate(length))
    }

    #[must_use]
    pub fn changed(self, address: &str) -> Self {
        self.altered(address, |bytes| {
            if let Some(last) = bytes.last_mut() {
                *last ^= 1;
            }
        })
    }

    #[must_use]
    pub fn asked(&self) -> Vec<String> {
        self.asked
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    fn altered(mut self, address: &str, alter: impl Fn(&mut Vec<u8>)) -> Self {
        self.served
            .iter_mut()
            .filter(|(at, _)| at == address)
            .for_each(|(_, bytes)| alter(bytes));
        self
    }
}

impl Download for FakeDownload {
    fn download(&self, address: &str, _most: u64, to: &Path) -> Result<(), String> {
        self.asked
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(address.to_owned());
        let served = self.served.iter().find(|(at, _)| at == address);
        let (_, bytes) = served.ok_or("the fake serves nothing there")?;
        fs::write(to, bytes).map_err(|error| error.to_string())
    }
}
