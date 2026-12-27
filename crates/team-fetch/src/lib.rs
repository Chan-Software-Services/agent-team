#![forbid(unsafe_code)]

pub mod address;
#[cfg(feature = "contract-suite")]
pub mod contract;
pub mod failure;
pub mod fake;
pub mod fetcher;
pub mod link;
pub mod moment;
pub mod record;
pub mod text;
