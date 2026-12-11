use std::path::{Path, PathBuf};

use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Kind, Link};
use team_fetch::record::Fetched;

use crate::capability::Capabilities;
use crate::page::Reader;
use crate::stage::Runner;

pub struct Web<'a> {
    runner: &'a dyn Runner,
    capabilities: Capabilities<'a>,
    work: PathBuf,
}

impl<'a> Web<'a> {
    #[must_use]
    pub fn new(runner: &'a dyn Runner, capabilities: Capabilities<'a>, work: &Path) -> Self {
        Self {
            runner,
            capabilities,
            work: work.to_path_buf(),
        }
    }
}

impl Fetcher for Web<'_> {
    fn kind(&self) -> Kind {
        Kind::Web
    }

    fn capability(&self) -> Capability {
        self.capabilities.of(Kind::Web)
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        if link.kind() != Kind::Web {
            return Err(Failure::KindNotRead(link.kind()));
        }
        self.runner.ready()?;
        self.capabilities.suffice_for(Kind::Web)?;
        let mut reader = Reader::new(self.runner, &self.capabilities, &self.work);
        let page = reader.read(link)?;
        Ok(reader.fetched(link, page))
    }
}
