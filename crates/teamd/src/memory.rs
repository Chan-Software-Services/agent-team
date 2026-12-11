use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Reply, Shared, not_built};

pub fn collect(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::MemoryCollect))
}

pub fn list(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::MemoryList))
}

pub fn approve(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::MemoryApprove))
}

pub fn drop(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::MemoryDrop))
}

pub fn ticket(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::MemoryTicket))
}
