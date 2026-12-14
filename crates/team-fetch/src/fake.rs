use std::collections::BTreeMap;
use std::num::NonZeroUsize;
use std::sync::{Mutex, PoisonError};

use crate::failure::{Failure, Tool};
use crate::fetcher::{Capability, Extent, Fetcher};
use crate::link::{Kind, Link};
use crate::moment::Look;
use crate::record::{Fetched, Image, Shows};
use crate::text::{Line, Text};

pub const CANNED_PNG: &[u8] = b"canned image";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Canned {
    Page { title: String, text: String },
    LoginWall,
    PrivateAddress,
}

#[derive(Debug)]
pub struct FakeFetcher {
    kind: Kind,
    canned: Canned,
    missing: Option<Tool>,
    arguments: Mutex<Vec<String>>,
}

impl FakeFetcher {
    #[must_use]
    pub fn new(kind: Kind, canned: Canned) -> Self {
        Self {
            kind,
            canned,
            missing: None,
            arguments: Mutex::default(),
        }
    }

    #[must_use]
    pub fn without(self, tool: Tool) -> Self {
        Self {
            missing: Some(tool),
            ..self
        }
    }

    #[must_use]
    pub fn arguments(&self) -> Vec<String> {
        self.arguments
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

impl Fetcher for FakeFetcher {
    fn kind(&self) -> Kind {
        self.kind
    }

    fn capability(&self) -> Capability {
        Capability {
            extent: if self.missing.is_some() {
                Extent::None
            } else {
                Extent::Whole
            },
            missing: self.missing.into_iter().collect(),
        }
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        if let Some(tool) = self.missing {
            return Err(Failure::MissingTool {
                kind: self.kind,
                tool,
            });
        }
        self.arguments
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(link.address().to_owned());
        let host = link.host().clone();
        let (title, text) = match &self.canned {
            Canned::Page { title, text } => (title, text),
            Canned::LoginWall => return Err(Failure::LoginWall { host }),
            Canned::PrivateAddress => return Err(Failure::PrivateAddress { host }),
        };
        Ok(Fetched {
            link: link.clone(),
            kind: self.kind,
            title: Line::read(title),
            author: None,
            published: None,
            text: Text::read(text).ok_or(Failure::NothingReadable)?,
            source: "canned page",
            missing: Vec::new(),
            hosts: vec![host],
            tools: BTreeMap::new(),
            images: Vec::new(),
        })
    }

    fn look(&self, link: &Link, _video: NonZeroUsize, look: &Look) -> Result<Fetched, Failure> {
        if !matches!(self.kind, Kind::Reel | Kind::Video) {
            return Err(Failure::NoVideo(link.kind()));
        }
        let fetched = self.fetch(link)?;
        let Look::At(moments) = look else {
            return Ok(Fetched {
                text: Text::read("The picture changes at:\n0:00")
                    .ok_or(Failure::NothingReadable)?,
                source: "canned changes",
                ..fetched
            });
        };
        let times = moments.iter().map(|at| at.to_string()).collect::<Vec<_>>();
        Ok(Fetched {
            text: Text::read(&format!("Frames at:\n{}", times.join("\n")))
                .ok_or(Failure::NothingReadable)?,
            source: "canned frames",
            images: moments
                .iter()
                .map(|at| Image {
                    png: CANNED_PNG.to_vec(),
                    shows: Shows::At(at),
                })
                .collect(),
            ..fetched
        })
    }
}
