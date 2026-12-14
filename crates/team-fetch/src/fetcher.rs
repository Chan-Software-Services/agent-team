use std::num::NonZeroUsize;

use serde::Serialize;

use crate::failure::{Failure, Tool};
use crate::link::{Kind, Link};
use crate::moment::Look;
use crate::record::Fetched;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Extent {
    Whole,
    CaptionAlone,
    None,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Capability {
    pub extent: Extent,
    pub missing: Vec<Tool>,
}

pub trait Fetcher {
    fn kind(&self) -> Kind;
    fn capability(&self) -> Capability;
    fn fetch(&self, link: &Link) -> Result<Fetched, Failure>;

    fn look(&self, link: &Link, _video: NonZeroUsize, _look: &Look) -> Result<Fetched, Failure> {
        Err(Failure::NoVideo(link.kind()))
    }
}
