use std::path::{Path, PathBuf};

use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Extent, Fetcher};
use team_fetch::link::{Kind, Link};
use team_fetch::record::Fetched;

use crate::capability::Capabilities;
use crate::page::Reader;
use crate::stage::Runner;

pub struct Paper<'a> {
    runner: &'a dyn Runner,
    capabilities: Capabilities<'a>,
    work: PathBuf,
}

impl<'a> Paper<'a> {
    #[must_use]
    pub fn new(runner: &'a dyn Runner, capabilities: Capabilities<'a>, work: &Path) -> Self {
        Self {
            runner,
            capabilities,
            work: work.to_path_buf(),
        }
    }
}

impl Fetcher for Paper<'_> {
    fn kind(&self) -> Kind {
        Kind::Paper
    }

    fn capability(&self) -> Capability {
        self.capabilities.of(Kind::Paper)
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        if link.kind() != Kind::Paper {
            return Err(Failure::KindNotRead(link.kind()));
        }
        self.runner.ready()?;
        let Capability { extent, missing } = self.capability();
        if let (Extent::None, Some(tool)) = (extent, missing.first()) {
            return Err(Failure::MissingTool {
                kind: Kind::Paper,
                tool: *tool,
            });
        }
        let mut reader = Reader::new(self.runner, &self.capabilities, &self.work);
        let page = reader.read(link)?;
        Ok(reader.fetched(link, page))
    }
}
